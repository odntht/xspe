#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/ci/affected-tests.py on a throwaway project (test ci_affected_tests): a git repository with five tests
(a fixture's setup, one that requires it, one whose program the build makes), configured with CMake and Ninja and
never built, and ranges of one and two commits; prints OK, or each case that differs.

  test-affected-tests.py [CMAKE [NINJA]]   (default: cmake and ninja on PATH)"""
import importlib.util, os, shutil, subprocess, sys, tempfile

sys.dont_write_bytecode = True  # the source tree stays as it is
HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, 'affected-tests.py')
CMAKE = sys.argv[1] if len(sys.argv) > 1 else shutil.which('cmake')
NINJA = sys.argv[2] if len(sys.argv) > 2 else shutil.which('ninja')
bad = 0

FILES = {
    'CMakeLists.txt': '''cmake_minimum_required(VERSION 3.20)
project(fake NONE)
enable_testing()
# a generator, built only to check its committed output again
option(XSPE_REGEN "build the generator" OFF)
if(XSPE_REGEN)
    add_subdirectory(tools/fakegen)
endif()
add_custom_command(OUTPUT ${CMAKE_BINARY_DIR}/gen.txt
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_SOURCE_DIR}/gen.in ${CMAKE_BINARY_DIR}/gen.txt
    DEPENDS ${CMAKE_SOURCE_DIR}/gen.in)
add_custom_target(gen ALL DEPENDS ${CMAKE_BINARY_DIR}/gen.txt)
configure_file(${CMAKE_SOURCE_DIR}/prelude.lisp ${CMAKE_BINARY_DIR}/prelude.lisp COPYONLY)
add_custom_command(OUTPUT ${CMAKE_BINARY_DIR}/runme
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_SOURCE_DIR}/runme.in ${CMAKE_BINARY_DIR}/runme
    DEPENDS ${CMAKE_SOURCE_DIR}/runme.in)
add_custom_target(make_runme ALL DEPENDS ${CMAKE_BINARY_DIR}/runme)
option(FAKE_X "the test t_x" OFF)
set(FAKE_GOLDEN ${CMAKE_SOURCE_DIR}/golden CACHE PATH "a folder of the source tree, each tree its own")
include(tests.cmake)
''',
    'tests.cmake': '''# two Lisp files and a golden; a file the build makes (a fixture's setup); one Lisp file (it
# requires the fixture); a program the build makes, not built yet (ctest's own list leaves its command out)
add_test(NAME t_lisp COMMAND ${CMAKE_COMMAND} "-DINPUT=${CMAKE_SOURCE_DIR}/a.lisp;${CMAKE_SOURCE_DIR}/b.lisp"
    -DEXPECTED=${CMAKE_SOURCE_DIR}/golden/t_lisp.out -DSRC=${CMAKE_SOURCE_DIR} -P ${CMAKE_SOURCE_DIR}/run.cmake)
add_test(NAME t_gen COMMAND ${CMAKE_COMMAND} -DGEN=${CMAKE_BINARY_DIR}/gen.txt -DDATA=${CMAKE_SOURCE_DIR}/data
    -P ${CMAKE_SOURCE_DIR}/check.cmake)
set_tests_properties(t_gen PROPERTIES FIXTURES_SETUP g)
add_test(NAME t_use COMMAND ${CMAKE_COMMAND} "-DINPUT=${CMAKE_SOURCE_DIR}/prelude.lisp;${CMAKE_SOURCE_DIR}/c.lisp"
    -DSRC=${CMAKE_SOURCE_DIR}
    -P ${CMAKE_SOURCE_DIR}/run.cmake)
set_tests_properties(t_use PROPERTIES FIXTURES_REQUIRED g)
add_test(NAME t_run COMMAND ${CMAKE_BINARY_DIR}/runme ${CMAKE_SOURCE_DIR}/e.lisp)
if(XSPE_REGEN AND TARGET fakegen)
    add_test(NAME fake_regen COMMAND $<TARGET_FILE:fakegen>)
endif()
# a test whose input list is a response file the configure step writes (xspe_search_fixture's tests/rsp/*.rsp, a
# test's ctil options), run by a program the build makes (ctil): without it, its command is CTestTestfile.cmake's
file(WRITE ${CMAKE_BINARY_DIR}/inputs.rsp "${CMAKE_SOURCE_DIR}/f.lisp\n")
add_test(NAME t_rsp COMMAND ${CMAKE_BINARY_DIR}/runme @${CMAKE_BINARY_DIR}/inputs.rsp)
if(FAKE_X)
    add_test(NAME t_x COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_SOURCE_DIR} -P ${CMAKE_SOURCE_DIR}/sub.cmake)
endif()
''',
    'run.cmake': '''include(${CMAKE_CURRENT_LIST_DIR}/common.cmake)
string(REPLACE "${SRC}" "<src>" shown "${INPUT}")
message("${shown}")
''',
    'common.cmake': 'set(x 1)\n',
    'check.cmake': 'include(${CMAKE_CURRENT_LIST_DIR}/own/own.cmake)\nfile(READ ${GEN} t)\nfile(READ ${DATA}/one.txt d)\n',
    'own/own.cmake': 'set(_own ${CMAKE_CURRENT_LIST_DIR})\nfile(READ ${_own}/one.txt o)\n',
    'own/one.txt': '1\n', 'own/two.txt': '2\n',
    'data/one.txt': '1\n', 'data/two.txt': '2\n',
    'tools/fakegen/CMakeLists.txt': 'add_executable(fakegen main.c)\n',
    'tools/fakegen/main.c': 'int main(void) { return 0; }\n',
    'runme.in': '#!/bin/sh\n', 'e.lisp': '(e)\n', 'prelude.lisp': '(defconstant +k+ #x10)\n',
    'a.lisp': '(a)\n', 'f.lisp': '(f)\n', 'b.lisp': '(b)\n', 'c.lisp': '(c)\n', 'gen.in': 'g\n', 'golden/t_lisp.out': 'a b\n',
    'README.md': 'fake\n',
}


def sh(*cmd, cwd=None):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit('setup failed: %s: %s' % (' '.join(cmd), (r.stderr or r.stdout).strip()[-400:]))
    return r.stdout


def write(repo, name, text):
    p = os.path.join(repo, name)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'w') as f:
        f.write(text)


def commit(repo, msg, **files):
    for name, text in files.items():
        write(repo, name.replace('__', '/').replace('_dot_', '.'), text)
    sh('git', '-C', repo, 'add', '-A')
    sh('git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false', 'commit', '-qm',
       msg)
    return sh('git', '-C', repo, 'rev-parse', 'HEAD').strip()


def configure(repo, build, *more):
    sh(CMAKE, *more, '-S', repo, '-B', build, '-G', 'Ninja', '-DCMAKE_MAKE_PROGRAM=' + NINJA)


def tool(*args):
    r = subprocess.run([sys.executable, TOOL] + list(args), capture_output=True, text=True,
                       env=dict(os.environ, PYTHONDONTWRITEBYTECODE='1'))
    return r.returncode, r.stdout + r.stderr


def case(name, got, rc=0, has=(), hasnot=()):
    global bad
    code, out = got
    miss = [h for h in has if h not in out]
    extra = [h for h in hasnot if h in out]
    if code != rc or miss or extra:
        bad += 1
        print('FAIL %s: exit %d (want %d), missing %s, unwanted %s\n%s' % (name, code, rc, miss, extra, out))


# the parts that need no tree
spec = importlib.util.spec_from_file_location('affected_tests', TOOL)
at = importlib.util.module_from_spec(spec)
spec.loader.exec_module(at)
r = {'files': {'a.lisp'}, 'prefixes': {'d/'}, 'hfiles': set(), 'hprefixes': {'x/', ''}}
for path, want, whole in (('a.lisp', True, True), ('d/e.lisp', True, True), ('x/p.h', True, True),
                          ('x/README.md', False, True), ('y/q.h', True, True), ('y/q.h', False, False)):
    if at.hits(path, r, whole) != want:
        bad += 1
        print('FAIL hits(%s, whole=%s): %s' % (path, whole, not want))
code = at.code_of('set(a 1) # one\n#[[ two\nlines ]]\nset(b "x # y")\n')
if code != ['set', '(', 'a', '1', ')', 'set', '(', 'b', '"x # y"', ')']:
    bad += 1
    print('FAIL code_of: %s' % code)
if at.code_of('set(a  1)\n# new\n') != at.code_of('set(a 1)'):
    bad += 1
    print('FAIL code_of: layout and a comment changed what CMake runs')
if at.ctest_regex(['a.b', 'c+d']) != r'^(a\.b|c\+d)$':
    bad += 1
    print('FAIL ctest_regex: %s' % at.ctest_regex(['a.b', 'c+d']))
if at.cache_keys_declared('option(K "k" ON)\nset(L 1 CACHE STRING "l")\nset(M 2)\n') != {'K', 'L'}:
    bad += 1
    print('FAIL cache_keys_declared')
# a test with no command in one tree (in neither ctest's list nor CTestTestfile.cmake): nothing to compare, so no
# "command line changed"; one with a command in both is compared
class FakeReads:
    def __init__(self, tests):
        self.tests = {n: {'argv': a, 'files': set(f), 'prefixes': set(), 'written': {}} for n, (a, f) in tests.items()}
got, gone = at.compare(FakeReads({'t_none': (['$B/prog', 'x'], ['x.lisp']), 't_cmd': (['$B/prog', 'y'], [])}),
                       FakeReads({'t_none': ([], []), 't_cmd': (['$B/prog', 'z'], [])}))
if got != {'t_cmd': 'its command line changed'} or gone:
    bad += 1
    print('FAIL compare with a test that has no command in the base tree: %s, %s' % (got, gone))

if not CMAKE or not NINJA:
    sys.exit('this test needs cmake and ninja: cmake is %s, ninja is %s' % (CMAKE, NINJA))

with tempfile.TemporaryDirectory() as tmp:
    repo, build = os.path.join(tmp, 'src'), os.path.join(tmp, 'build')
    os.makedirs(repo)
    sh('git', 'init', '-q', '-b', 'main', repo)
    for name, text in FILES.items():
        write(repo, name, text)
    base = commit(repo, 'base')
    sh('git', '-C', repo, 'update-ref', 'refs/remotes/origin/main', base)

    # a two-commit range: a Lisp file, then the test's golden and a file nothing reads
    commit(repo, 'b', b_dot_lisp='(b 2)\n')
    two = commit(repo, 'golden, readme', golden__t_lisp_dot_out='a b 2\n', README_dot_md='fake 2\n')
    configure(repo, build)
    case('two commits', tool('--build', build, base + '..HEAD'),
         has=["ctest --test-dir %s -R '^(t_lisp)$'" % os.path.realpath(build),
              '  t_lisp: b.lisp, golden/t_lisp.out\n', 'reached: 1 of 5 tests; 4 reach none of the changed files',
              'not reached: README.md: no test of this tree reads it, nor its configure step'])
    # B alone: against origin/main's merge base, the same answer
    case('B alone', tool('--build', build, 'HEAD'), has=["-R '^(t_lisp)$'", 'since the merge base ' + base[:12]])

    # a file the build makes from a source (ninja -t inputs), and the test that requires its fixture
    commit(repo, 'gen', gen_dot_in='g 2\n')
    case('built input, fixture', tool('--build', build, two + '...HEAD'),
         has=["-R '^(t_gen|t_use)$'", '  t_gen: gen.in\n', '  t_use: gen.in (through fixture g)\n'])
    # a script a -P script includes: the two tests that run it; the source root a text command names is no read
    commit(repo, 'common', common_dot_cmake='set(x 2)\n')
    case('included script', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_lisp|t_use)$'", '  t_lisp: common.cmake\n'], hasnot=['whole source tree'])
    # a program the build makes, not built: its command from CTestTestfile.cmake, what ninja makes it from
    commit(repo, 'runme', runme_dot_in='#!/bin/sh\nexit 0\n', e_dot_lisp='(e 2)\n')
    case('program not built', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_rsp|t_run)$'", '  t_run: e.lisp, runme.in\n', '  t_rsp: runme.in\n'])
    # a folder a script is given: only the file it names under it
    commit(repo, 'data', data__one_dot_txt='1 2\n', data__two_dot_txt='2 2\n')
    case('folder given to a script', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_gen|t_use)$'", '  t_gen: data/one.txt\n', '  t_use: data/one.txt (through fixture g)\n',
              'not reached: data/two.txt: no test of this tree reads it'])
    # a script that keeps its own folder in a variable (tests/goldcmp.cmake): only the file it names under it
    commit(repo, 'own', own__one_dot_txt='1 2\n', own__two_dot_txt='2 2\n')
    case('a script keeps its own folder', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_gen|t_use)$'", '  t_gen: own/one.txt\n',
              'not reached: own/two.txt: no test of this tree reads it'])
    # a generator nothing in this tree builds: said, with the regen test of the configuration that builds it
    commit(repo, 'gen tool', tools__fakegen__main_dot_c='int main(void) { return 1; }\n')
    case('generator', tool('--build', build, 'HEAD~1..HEAD'),
         has=['reached: 0 of 5 tests', 'not reached: tools/fakegen/main.c: no test of this tree reads it; '
              'XSPE_REGEN=ON runs the regen: fake_regen (under if(XSPE_REGEN AND TARGET fakegen))'])

    # refusals, each naming the value given
    case('not configured', tool('--build', os.path.join(tmp, 'none'), 'HEAD'), rc=2,
         has=['none is not a configured build tree: it has no CMakeCache.txt'])
    head = sh('git', '-C', repo, 'rev-parse', 'HEAD').strip()
    prev = sh('git', '-C', repo, 'rev-parse', 'HEAD~1').strip()
    case('range end not the tree', tool('--build', build, base + '..HEAD~1'), rc=2,
         has=['whose HEAD is %s; the range ends at %s (HEAD~1)' % (head[:12], prev[:12])])
    case('no such revision', tool('--build', build, base + '..nosuch'), rc=2, has=['nosuch is not a commit of'])
    case('one side empty', tool('--build', build, '..HEAD'), rc=2,
         has=['RANGE ..HEAD needs a revision on each side'])
    case('unknown option', tool('--build', build, '--bogus', 'HEAD'), rc=2, has=['unrecognized arguments: --bogus'])

    # a comment of a file the configure step reads: refused until configured again, then nothing, no base tree
    commit(repo, 'rsp input', f_dot_lisp='(f 2)\n')
    case('a file named in a response file', tool('--build', build, 'HEAD~1..HEAD'), has=["-R '^(t_rsp)$'"])

    commit(repo, 'comment', tests_dot_cmake=FILES['tests.cmake'].replace('# two Lisp files', '# the two Lisp files'))
    case('configure stale', tool('--build', build, 'HEAD~1..HEAD'), rc=2,
         has=['needs its configure step again', 'run cmake on it first'])
    configure(repo, build)
    case('comments only', tool('--build', build, 'HEAD~1..HEAD'),
         has=['reached: 0 of 5 tests', 'comments only: tests.cmake'], hasnot=['base tree'])
    if os.path.exists(os.path.join(build, 'affected-base')):
        bad += 1
        print('FAIL comments only: a base tree was made')

    # a Lisp file the configure step copies: a change after its '#' is no CMake comment; its test, and the base tree
    commit(repo, 'prelude', prelude_dot_lisp='(defconstant +k+ #x20)\n')
    configure(repo, build)
    case('configure input not CMake', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_use)$'", '  t_use: prelude.lisp\n', 'configure: prelude.lisp changed; base tree configured'],
         hasnot=['comments only'])
    # a change the configure step runs: an option's default (declared in the changed file: the base tree takes
    # its own, so t_x, registered under it in both, is new), a command that grows, a test added; t_x and t_py read
    # the whole tree (a script that hands the source root on to another configure, a script run by its interpreter)
    lists = FILES['CMakeLists.txt'].replace('"the test t_x" OFF', '"the test t_x" ON').replace(
        'include(tests.cmake)', 'add_custom_target(faketool)\ninclude(tests.cmake)')
    tests = FILES['tests.cmake'].replace('${CMAKE_SOURCE_DIR}/c.lisp"', '${CMAKE_SOURCE_DIR}/c.lisp;'
                                         '${CMAKE_SOURCE_DIR}/a.lisp"')
    tests += 'add_test(NAME t_py COMMAND python3 ${CMAKE_SOURCE_DIR}/check.py)\n'
    tests += 'if(TARGET faketool)\n    add_test(NAME t_tool COMMAND ${CMAKE_COMMAND} -E true)\nendif()\n'
    commit(repo, 'configure', CMakeLists_dot_txt=lists, tests_dot_cmake=tests,
           sub_dot_cmake='execute_process(COMMAND ${CMAKE_COMMAND} -S ${SRC}/sub -DXSPE_SRC=${SRC})\n',
           check_dot_py='print(open("README.md").read())\n', tools__faketool__notes_dot_txt='notes\n')
    configure(repo, build, '--fresh')  # a tree keeps an option's old default in its cache: a new tree takes ON
    # the tree's program built, the base tree's not (it is never built): t_rsp's command is ctest's in one,
    # CTestTestfile.cmake's in the other, the same command, not a change
    sh(NINJA, '-C', build, 'make_runme')
    mb = sh('git', '-C', repo, 'rev-parse', 'HEAD~1').strip()
    got = tool('--build', build, 'HEAD~1..HEAD')
    case('configure: base tree made', got,
         has=["-R '^(t_py|t_tool|t_use|t_x)$'",
              '  t_use: the configure step (CMakeLists.txt, tests.cmake): its command line changed',
              '  t_x: the configure step (CMakeLists.txt, tests.cmake): new',
              'base tree configured in %s' % os.path.realpath(os.path.join(build, 'affected-base', 'build')),
              'note: FAKE_X is ON in the tree and OFF in the base tree, which takes its own default'],
         hasnot=['t_lisp:', 't_gen:', 'FAKE_GOLDEN', 't_rsp:', 't_run:'])
    at = subprocess.run(['git', '-C', os.path.join(build, 'affected-base', 'src'), 'rev-parse', 'HEAD'],
                        capture_output=True, text=True).stdout.strip()
    if at != mb:
        bad += 1
        print('FAIL base tree: its source is at %s, the merge base is %s' % (at, mb))
    case('configure: base tree reused', tool('--build', build, 'HEAD~1..HEAD'),
         has=['base tree reused, already at the merge base'])
    # the two tests that read the whole tree: any change reaches them, and the line says why
    commit(repo, 'readme', README_dot_md='fake 3\n')
    case('whole tree', tool('--build', build, 'HEAD~1..HEAD'),
         has=["-R '^(t_py|t_x)$'", '  t_x: every changed file (it reads the whole source tree: sub.cmake:1 hands on '
              'the source tree (${SRC}))',
              '  t_py: every changed file (it reads the whole source tree: check.py runs in its interpreter',
              'read only by the 2 tests that read the whole tree: README.md: no other test of this tree reads it, nor '
              'its configure step'])
    # a file of a tools/ folder whose tests this tree registers: no other configuration is named for it
    commit(repo, 'notes', tools__faketool__notes_dot_txt='notes 2\n')
    case('tool folder registered here', tool('--build', build, 'HEAD~1..HEAD'),
         has=['read only by the 2 tests that read the whole tree: tools/faketool/notes.txt: no other test of this tree '
              'reads it, nor its configure step'], hasnot=['another configuration', 't_tool:'])
    # a CONFIGURE_DEPENDS glob: ninja re-checks it on every run and its dry run always re-runs CMake; the tree is
    # taken while its globs and the files its configure step read are as they were
    lists_glob = lists.replace('include(tests.cmake)', 'file(GLOB sdms CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/sdm/*.sdm)'
                                                       '\ninclude(tests.cmake)')
    commit(repo, 'glob', CMakeLists_dot_txt=lists_glob, sdm__a_dot_sdm='a\n')
    configure(repo, build)
    case('glob tree taken', tool('--build', build, 'HEAD~1..HEAD'),
         has=['configure: CMakeLists.txt changed', 'reached: '], hasnot=['needs its configure step again'])
    write(repo, 'sdm/b.sdm', 'b\n')
    case('glob changed', tool('--build', build, 'HEAD~1..HEAD'), rc=2,
         has=['needs its configure step again (a CONFIGURE_DEPENDS glob changed: +$S/sdm/b.sdm)'])
    os.remove(os.path.join(repo, 'sdm', 'b.sdm'))
    commit(repo, 'tests', tests_dot_cmake=tests + '# a comment\n')
    case('glob tree, a CMake file after it', tool('--build', build, 'HEAD~1..HEAD'), rc=2,
         has=["needs its configure step again (tests.cmake changed after it ("])
    configure(repo, build)
    case('glob tree configured again', tool('--build', build, 'HEAD~1..HEAD'),
         has=['comments only: tests.cmake'], hasnot=['needs its configure step again'])
    # a range that adds a machine (#872): the merge base has no src/sys/<machine>/machine.cmake, so the base tree
    # is not configured and every test of the machine's build is new (both without and with an existing affected-base)
    lists_mach = lists_glob.replace(
        'include(tests.cmake)',
        'set(XSPE_MACHINE base CACHE STRING "the machine")\n'
        'if(NOT EXISTS ${CMAKE_SOURCE_DIR}/src/sys/${XSPE_MACHINE}/machine.cmake)\n'
        '    message(FATAL_ERROR "XSPE_MACHINE=${XSPE_MACHINE}: no src/sys/${XSPE_MACHINE}/machine.cmake")\n'
        'endif()\n'
        'include(src/sys/${XSPE_MACHINE}/machine.cmake)\n'
        'include(tests.cmake)')
    commit(repo, 'base machine', CMakeLists_dot_txt=lists_mach, src__sys__base__machine_dot_cmake='set(MACH base)\n')
    mb_mach = sh('git', '-C', repo, 'rev-parse', 'HEAD').strip()
    commit(repo, 'add flash machine', src__sys__flash__machine_dot_cmake='set(MACH flash)\n')
    build_flash = os.path.join(tmp, 'build-flash')
    configure(repo, build_flash, '-DXSPE_MACHINE=flash')
    case('new machine added in range', tool('--build', build_flash, 'HEAD~1..HEAD'),
         has=["-R '^(t_gen|t_lisp|t_py|t_rsp|t_run|t_tool|t_use|t_x)$'",
              'reached: 8 of 8 tests; 0 reach none of the changed files',
              'base tree not configured: XSPE_MACHINE=flash has no src/sys/flash/machine.cmake at the merge base '
              + mb_mach[:12] + ' (every test is new)'],
         hasnot=['no src/sys/flash/machine.cmake\n'])
    if os.path.exists(os.path.join(build_flash, 'affected-base')):
        bad += 1
        print('FAIL new machine: a base tree was made')
    # same when an affected-base worktree is already present from an earlier run
    os.makedirs(os.path.join(build_flash, 'affected-base'), exist_ok=True)
    case('new machine with kept affected-base', tool('--build', build_flash, 'HEAD~1..HEAD'),
         has=['reached: 8 of 8 tests; 0 reach none of the changed files',
              'base tree not configured: XSPE_MACHINE=flash has no src/sys/flash/machine.cmake'])
    sh('git', '-C', repo, 'worktree', 'remove', '--force', os.path.join(build, 'affected-base', 'src'))

    # --targets flag: maps affected tests to their minimal CMake build targets, and Windows-style path parity
    # Create a dedicated repo for --targets and Lisp definition-level reachability
    repo2 = os.path.join(tmp, 'repo2')
    build2 = os.path.join(tmp, 'build2')
    os.makedirs(repo2)
    sh('git', '-C', repo2, 'init', '-q')
    sh('git', '-C', repo2, 'config', 'user.email', 't@example.com')
    sh('git', '-C', repo2, 'config', 'user.name', 't')
    commit(repo2, 'base repo2',
           CMakeLists_dot_txt=(
               'cmake_minimum_required(VERSION 3.20)\n'
               'project(fake2 C)\n'
               'enable_testing()\n'
               'add_executable(ctil ctil.c)\n'
               'add_executable(other other.c)\n'
               'add_test(NAME t_ctil_a COMMAND $<TARGET_FILE:ctil> ${CMAKE_SOURCE_DIR}/lib.lisp ${CMAKE_SOURCE_DIR}/use_a.lisp)\n'
               'add_test(NAME t_ctil_b COMMAND $<TARGET_FILE:ctil> ${CMAKE_SOURCE_DIR}/lib.lisp ${CMAKE_SOURCE_DIR}/use_b.lisp)\n'
               'add_test(NAME t_ctil_macro COMMAND $<TARGET_FILE:ctil> ${CMAKE_SOURCE_DIR}/lib.lisp ${CMAKE_SOURCE_DIR}/use_macro.lisp)\n'
               'add_test(NAME t_ctil_read COMMAND $<TARGET_FILE:ctil> --read ${CMAKE_SOURCE_DIR}/lib.lisp ${CMAKE_SOURCE_DIR}/use_b.lisp)\n'
               'add_test(NAME t_other COMMAND $<TARGET_FILE:other> ${CMAKE_SOURCE_DIR}/other.txt)\n'
               'add_executable(uring_5.15 other.c)\n'
               'add_test(NAME t_uring COMMAND $<TARGET_FILE:uring_5.15> ${CMAKE_SOURCE_DIR}/uring.txt)\n'
           ),
           ctil_dot_c='int main(void) { return 0; }\n',
           other_dot_c='int main(void) { return 0; }\n',
           other_dot_txt='hi\n', uring_dot_txt='hi\n',
           lib_dot_lisp=(
               '(defpackage :test (:use :cl))\n'
               '(in-package :test)\n'
               '(defconstant +pure+ 10)\n'
               '(defmacro with-b (x) `(fn-b ,x))\n'
               '(defun helper-a () (+ +pure+ 1))\n'
               '(defun fn-a () (helper-a))\n'
               '(defun fn-b (x) (+ x 2))\n'
               '(defun fn-unused () 99)\n'
           ),
           use_a_dot_lisp='(in-package :test)\n(defun main () (fn-a))\n(main)\n',
           use_b_dot_lisp='(in-package :test)\n(defun main () (fn-b 3))\n(main)\n',
           use_macro_dot_lisp='(in-package :test)\n(defun main () (with-b 4))\n(main)\n')
    sh('git', '-C', repo2, 'branch', '-M', 'main')
    configure(repo2, build2)

    # Pure defun change in lib.lisp affecting only fn-a -> only t_ctil_a and t_ctil_read (which uses --read) run;
    # t_ctil_b and t_ctil_macro are pruned! Also verify --targets only pulls target `ctil`, not `other`.
    commit(repo2, 'edit helper-a defun',
           lib_dot_lisp=(
               '(defpackage :test (:use :cl))\n'
               '(in-package :test)\n'
               '(defconstant +pure+ 10)\n'
               '(defmacro with-b (x) `(fn-b ,x))\n'
               '(defun helper-a () (+ +pure+ 2))\n'
               '(defun fn-a () (helper-a))\n'
               '(defun fn-b (x) (+ x 2))\n'
               '(defun fn-unused () 99)\n'
           ))
    case('definition-level reach (defun helper-a) and --targets',
         tool('--build', build2, '--targets', 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_read)$'",
              'targets: ctil',
              'definition-level reach (lib.lisp: HELPER-A): pruned 2 test(s)'],
         hasnot=['t_ctil_b', 't_ctil_macro', 't_other', 'other'])

    # Macro expansion reach: editing fn-b reaches t_ctil_b AND t_ctil_macro (via defmacro with-b -> fn-b), prunes t_ctil_a
    commit(repo2, 'edit fn-b defun',
           lib_dot_lisp=(
               '(defpackage :test (:use :cl))\n'
               '(in-package :test)\n'
               '(defconstant +pure+ 10)\n'
               '(defmacro with-b (x) `(fn-b ,x))\n'
               '(defun helper-a () (+ +pure+ 2))\n'
               '(defun fn-a () (helper-a))\n'
               '(defun fn-b (x) (+ x 3))\n'
               '(defun fn-unused () 99)\n'
           ))
    case('definition-level reach through macro (defun fn-b)',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_b|t_ctil_macro|t_ctil_read)$'",
              'definition-level reach (lib.lisp: FN-B): pruned 1 test(s)'],
         hasnot=['t_ctil_a'])

    # Conservative fallback: changing a defmacro falls back to whole-file reach (all 4 ctil tests run, 0 pruned)
    commit(repo2, 'edit defmacro falls back to whole-file',
           lib_dot_lisp=(
               '(defpackage :test (:use :cl))\n'
               '(in-package :test)\n'
               '(defconstant +pure+ 10)\n'
               '(defmacro with-b (x) `(fn-b (+ ,x 1)))\n'
               '(defun helper-a () (+ +pure+ 2))\n'
               '(defun fn-a () (helper-a))\n'
               '(defun fn-b (x) (+ x 3))\n'
               '(defun fn-unused () 99)\n'
           ))
    case('defmacro change falls back to whole-file reach',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    # Conservative fallback: changing in-package / defpackage falls back to whole-file reach
    commit(repo2, 'edit defpackage falls back',
           lib_dot_lisp=(
               '(defpackage :test (:use :cl) (:export #:fn-a))\n'
               '(in-package :test)\n'
               '(defconstant +pure+ 10)\n'
               '(defmacro with-b (x) `(fn-b (+ ,x 1)))\n'
               '(defun helper-a () (+ +pure+ 2))\n'
               '(defun fn-a () (helper-a))\n'
               '(defun fn-b (x) (+ x 3))\n'
               '(defun fn-unused () 99)\n'
           ))
    case('defpackage change falls back to whole-file reach',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    # Non-Lisp target change: editing other.txt -> --targets prints `other` only
    commit(repo2, 'edit other.txt for --targets', other_dot_txt='hi2\n')
    case('--targets maps non-ctil executable test to target',
         tool('--build', build2, '--targets', 'HEAD~1..HEAD'),
         has=["-R '^(t_other)$'", 'targets: other'],
         hasnot=['ctil'])

    # a target with a dot in its name: ninja's rule has it as .2e
    commit(repo2, 'edit uring.txt', uring_dot_txt='hi2\n')
    case('--targets with a dot in a target', tool('--build', build2, '--targets', 'HEAD~1..HEAD'),
         has=["-R '^(t_uring)$'", 'targets: uring_5.15\n'])

    # Top-level (eval-when ...) and (progn ...) unwrapping integration tests in repo2
    ew_base = (
        '(defpackage :test (:use :cl))\n'
        '(in-package :test)\n'
        '(eval-when (:compile-toplevel :load-toplevel :execute)\n'
        '  (export \'(fn-a fn-b fn-unused))\n'
        '  (declaim (notinline fn-a fn-b fn-unused))\n'
        '  (defstruct box val)\n'
        '  (defconstant +pure+ 10)\n'
        '  (defvar *nonpure* (make-tbl \'init-only))\n'
        '  (defmacro with-b (x) `(fn-b ,x))\n'
        '  (defun helper-a () (+ +pure+ 2))\n'
        '  (defun fn-a () (helper-a))\n'
        '  (progn\n'
        '    (defun fn-b (x) (+ x 3))\n'
        '    (defun fn-unused () 99)))\n'
    )
    commit(repo2, 'wrap lib.lisp in eval-when and progn', lib_dot_lisp=ew_base)

    # 1) Edit a single defun inside (eval-when (:compile-toplevel :load-toplevel :execute) ...) -> only t_ctil_a & t_ctil_read
    commit(repo2, 'edit helper-a inside eval-when',
           lib_dot_lisp=ew_base.replace('(defun helper-a () (+ +pure+ 2))',
                                        '(defun helper-a () (+ +pure+ 3))'))
    case('eval-when unwrap: single defun edit',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_read)$'",
              'definition-level reach (lib.lisp: HELPER-A): pruned 2 test(s)'],
         hasnot=['t_ctil_b', 't_ctil_macro', 't_other'])

    # 2) Edit pure-const defconstant inside eval-when -> transitive reach to t_ctil_a only (t_ctil_b & t_ctil_macro pruned!)
    commit(repo2, 'edit +pure+ inside eval-when',
           lib_dot_lisp=ew_base.replace('(defun helper-a () (+ +pure+ 2))',
                                        '(defun helper-a () (+ +pure+ 3))')
                               .replace('(defconstant +pure+ 10)', '(defconstant +pure+ 20)'))
    case('eval-when unwrap: pure-const defconstant transitive reach',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_read)$'",
              'definition-level reach (lib.lisp: +PURE+): pruned 2 test(s)'],
         hasnot=['t_ctil_b', 't_ctil_macro'])

    # 3) Edit fn-b inside nested (progn ...) inside (eval-when ...) -> reaches t_ctil_b, t_ctil_macro, t_ctil_read; prunes t_ctil_a
    ew_cur = ew_base.replace('(defun helper-a () (+ +pure+ 2))',
                             '(defun helper-a () (+ +pure+ 3))').replace(
                             '(defconstant +pure+ 10)', '(defconstant +pure+ 20)')
    commit(repo2, 'edit fn-b inside nested progn in eval-when',
           lib_dot_lisp=ew_cur.replace('(defun fn-b (x) (+ x 3))', '(defun fn-b (x) (+ x 4))'))
    case('progn inside eval-when: single defun transitive reach through macro',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_b|t_ctil_macro|t_ctil_read)$'",
              'definition-level reach (lib.lisp: FN-B): pruned 1 test(s)'],
         hasnot=['t_ctil_a'])

    # 4) Edit unused defun inside eval-when -> 0 non-read tests reached (only t_ctil_read)
    ew_cur = ew_cur.replace('(defun fn-b (x) (+ x 3))', '(defun fn-b (x) (+ x 4))')
    commit(repo2, 'edit fn-unused inside progn in eval-when',
           lib_dot_lisp=ew_cur.replace('(defun fn-unused () 99)', '(defun fn-unused () 100)'))
    case('eval-when + progn: unused defun prunes all 3 non-read tests',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_read)$'",
              'definition-level reach (lib.lisp: FN-UNUSED): pruned 3 test(s)'],
         hasnot=['t_ctil_a', 't_ctil_b', 't_ctil_macro'])

    # 5) Conservative fallbacks inside eval-when: defstruct, defmacro, non-pure defvar, situation change
    ew_cur = ew_cur.replace('(defun fn-unused () 99)', '(defun fn-unused () 100)')
    commit(repo2, 'edit defstruct inside eval-when falls back',
           lib_dot_lisp=ew_cur.replace('(defstruct box val)', '(defstruct box val tag)'))
    case('eval-when conservative fallback: defstruct',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    ew_cur = ew_cur.replace('(defstruct box val)', '(defstruct box val tag)')
    commit(repo2, 'edit defmacro inside eval-when falls back',
           lib_dot_lisp=ew_cur.replace('(defmacro with-b (x) `(fn-b ,x))',
                                       '(defmacro with-b (x) `(fn-b (+ ,x 2)))'))
    case('eval-when conservative fallback: defmacro',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    ew_cur = ew_cur.replace('(defmacro with-b (x) `(fn-b ,x))', '(defmacro with-b (x) `(fn-b (+ ,x 2)))')
    commit(repo2, 'edit non-pure defvar inside eval-when falls back',
           lib_dot_lisp=ew_cur.replace('(defvar *nonpure* (make-tbl \'init-only))',
                                       '(defvar *nonpure* (make-tbl \'init-only \'extra))'))
    case('eval-when conservative fallback: non-pure defvar',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    ew_cur = ew_cur.replace('(defvar *nonpure* (make-tbl \'init-only))', '(defvar *nonpure* (make-tbl \'init-only \'extra))')
    commit(repo2, 'edit eval-when situation list falls back',
           lib_dot_lisp=ew_cur.replace('(eval-when (:compile-toplevel :load-toplevel :execute)',
                                       '(eval-when (:load-toplevel :execute)'))
    case('eval-when conservative fallback: situation list changed',
         tool('--build', build2, 'HEAD~1..HEAD'),
         has=["-R '^(t_ctil_a|t_ctil_b|t_ctil_macro|t_ctil_read)$'"],
         hasnot=['definition-level reach'])

    # Path normalization & Lisp unit tests (unwrap, situations, defgeneric/defmethod, conservative fallbacks)
    spec = importlib.util.spec_from_file_location('affected_tests_mod', TOOL)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    if (mod._Tree(r'D:\Work\Build', r'D:\Work\Repo').rel(r'D:\Work\Repo\Src\Core.Lisp') != 'Src/Core.Lisp'
            or mod._lisp_sym_local('cost:register-vkcost') != 'REGISTER-VKCOST'
            or mod.lisp_changed_defs('(defun f (x) #.(+ 1 2))', '(defun f (x) #.(+ 1 3))') is not None):
        bad += 1
        print('FAIL unit parity checks')

    # Unit checks for lisp_changed_defs unwrapping and conservative fallbacks
    lcd = mod.lisp_changed_defs
    if (lcd('(eval-when (:compile-toplevel :load-toplevel :execute) (defun f () 1) (defun g () 2))',
            '(eval-when (:compile-toplevel :load-toplevel :execute) (defun f () 9) (defun g () 2))') != {'F'}
            or lcd('(progn (eval-when (:load-toplevel :execute) (defparameter *p* \'(a b))))',
                   '(progn (eval-when (:load-toplevel :execute) (defparameter *p* \'(a c))))') != {'*P*'}
            or lcd('(defun f () 1)', '(progn (defun f () 1))') != set()
            or lcd('(eval-when (:compile-toplevel) (defun f () 1))',
                   '(eval-when (:compile-toplevel) (defun f () 2))') is not None
            or lcd('(eval-when (:load-toplevel :execute) (defun f () 1))',
                   '(eval-when (:compile-toplevel :load-toplevel :execute) (defun f () 1))') is not None
            or lcd('(defun f () 1)',
                   '(eval-when (:compile-toplevel :load-toplevel :execute) (defun f () 1))') is not None
            or lcd('(defgeneric gf (x)) (defmethod gf ((x integer)) (+ x 1))',
                   '(defgeneric gf (x)) (defmethod gf ((x integer)) (+ x 2))') != {'GF'}
            or lcd('(declaim (notinline f))', '(declaim (inline f))') is not None
            or lcd('(proclaim \'(special *x*))', '(proclaim \'(special *y*))') is not None
            or lcd('(in-package :a)', '(in-package :b)') is not None
            or lcd('(definsn ppu addi "001110 rt:5 ra:5 si:16" 1)',
                   '(definsn ppu addi "001110 rt:5 ra:5 si:16" 2)') is not None
            or lcd('(defcostmodel m :isa :x86 :role :cpu)',
                   '(defcostmodel m :isa :x86 :role :gpu)') is not None
            or lcd('(define-entry e "e" () 1)', '(define-entry e "e" () 2)') is not None
            or lcd('(defvar *q* `(1 ,x))', '(defvar *q* `(2 ,x))') is not None):
        bad += 1
        print('FAIL lisp_changed_defs unit checks')

    # Unit checks for LispIndex._file_graph with eval-when, progn, pure-const, defmethod, and roots
    with tempfile.TemporaryDirectory() as ltmp:
        write(ltmp, 'lib.lisp',
              '(in-package :t)\n'
              '(eval-when (:compile-toplevel :load-toplevel :execute)\n'
              '  (export \'(u1 u2))\n'
              '  (declaim (notinline u1))\n'
              '  (defconstant +c1+ 1)\n'
              '  (defconstant +c2+ 2)\n'
              '  (defvar *np* (make-tbl \'fn-np))\n'
              '  (defun leaf-used () +c1+)\n'
              '  (defun leaf-unused () +c2+)\n'
              '  (defmethod gm ((x integer)) (leaf-used)))\n'
              '(progn (defun run-gm () (gm 1)))\n')
        write(ltmp, 'app.lisp', '(run-gm)\n')
        idx = mod.LispIndex(ltmp)
        if (not idx.reaches(['lib.lisp', 'app.lisp'], {'+C1+'})
                or not idx.reaches(['lib.lisp', 'app.lisp'], {'LEAF-USED'})
                or not idx.reaches(['lib.lisp', 'app.lisp'], {'GM'})
                or not idx.reaches(['lib.lisp', 'app.lisp'], {'FN-NP'})
                or idx.reaches(['lib.lisp', 'app.lisp'], {'+C2+'})
                or idx.reaches(['lib.lisp', 'app.lisp'], {'LEAF-UNUSED'})
                or idx.reaches(['lib.lisp', 'app.lisp'], {'U1'})):
            bad += 1
            print('FAIL LispIndex unit checks')

print('OK' if bad == 0 else '%d failed' % bad)
sys.exit(1 if bad else 0)
