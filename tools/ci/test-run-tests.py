#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/ci/run-tests.py on a throwaway project (test ci_run_tests): a git repository with a test that passes, one
that fails, a golden test that -DXSPE_ACCEPT=ON writes, and one that reads a file the build makes, configured with
CMake and Ninja; prints OK, or each case that differs.

  test-run-tests.py [CMAKE [NINJA]]   (default: cmake and ninja on PATH)"""
import os, re, shutil, subprocess, sys, tempfile

sys.dont_write_bytecode = True  # the source tree stays as it is
HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, 'run-tests.py')
CMAKE = sys.argv[1] if len(sys.argv) > 1 else shutil.which('cmake')
NINJA = sys.argv[2] if len(sys.argv) > 2 else shutil.which('ninja')
bad = 0

FILES = {
    'CMakeLists.txt': '''cmake_minimum_required(VERSION 3.20)
project(fake NONE)
enable_testing()
set(XSPE_CTIL_CACHE "" CACHE STRING "ctil's run cache (empty: the user's)")
set(XSPE_SEARCH_CACHE "" CACHE STRING "the plan searches' cache (empty: the user's)")
option(XSPE_ACCEPT "write the goldens" OFF)
add_custom_command(OUTPUT ${CMAKE_BINARY_DIR}/made.txt
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_SOURCE_DIR}/made.in ${CMAKE_BINARY_DIR}/made.txt
    DEPENDS ${CMAKE_SOURCE_DIR}/made.in)
add_custom_target(made DEPENDS ${CMAKE_BINARY_DIR}/made.txt)
add_test(NAME t_pass COMMAND ${CMAKE_COMMAND} -DIN=${CMAKE_SOURCE_DIR}/a.txt -P ${CMAKE_SOURCE_DIR}/pass.cmake)
add_test(NAME t_fail COMMAND ${CMAKE_COMMAND} -P ${CMAKE_SOURCE_DIR}/fail.cmake)
set_tests_properties(t_fail PROPERTIES LABELS bad)
add_test(NAME t_golden COMMAND ${CMAKE_COMMAND} -DGOT=${CMAKE_SOURCE_DIR}/b.txt
    -DEXPECTED=${CMAKE_SOURCE_DIR}/golden/t_golden.out -DACCEPT=${XSPE_ACCEPT} -P ${CMAKE_SOURCE_DIR}/golden.cmake)
set_tests_properties(t_golden PROPERTIES LABELS golden)
add_test(NAME t_made COMMAND ${CMAKE_COMMAND} -DIN=${CMAKE_BINARY_DIR}/made.txt -P ${CMAKE_SOURCE_DIR}/pass.cmake)
# a test that reads a target's output through a folder (no file of it on its command line) and names the target
add_custom_command(OUTPUT ${CMAKE_BINARY_DIR}/dir/made2.txt
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_SOURCE_DIR}/made.in ${CMAKE_BINARY_DIR}/dir/made2.txt
    DEPENDS ${CMAKE_SOURCE_DIR}/made.in)
add_custom_target(made2 DEPENDS ${CMAKE_BINARY_DIR}/dir/made2.txt)
add_test(NAME t_label COMMAND ${CMAKE_COMMAND} -DDIR=${CMAKE_BINARY_DIR}/dir -P ${CMAKE_SOURCE_DIR}/indir.cmake)
set_tests_properties(t_label PROPERTIES LABELS build:made2)
add_test(NAME t_serial1 COMMAND ${CMAKE_COMMAND} -DIN=${CMAKE_SOURCE_DIR}/a.txt -P ${CMAKE_SOURCE_DIR}/pass.cmake)
add_test(NAME t_serial2 COMMAND ${CMAKE_COMMAND} -P ${CMAKE_SOURCE_DIR}/fail.cmake)
set_tests_properties(t_serial1 t_serial2 PROPERTIES RUN_SERIAL ON LABELS serial FIXTURES_REQUIRED sfx)
# the serial tests' fixture: its setup appends a line each time it runs
add_test(NAME t_setup COMMAND ${CMAKE_COMMAND} -E echo setup-ran)
set_tests_properties(t_setup PROPERTIES FIXTURES_SETUP sfx)
# a fixture whose setup fails (a kit that does not build): the tests that need it, plain, RUN_SERIAL, and through a
# second fixture whose setup needs the first; a test that skips itself
add_test(NAME t_kit_setup COMMAND ${CMAKE_COMMAND} -P ${CMAKE_SOURCE_DIR}/fail.cmake)
set_tests_properties(t_kit_setup PROPERTIES FIXTURES_SETUP kit LABELS kit)
add_test(NAME t_kit1 COMMAND ${CMAKE_COMMAND} -E echo kit1-ran)
add_test(NAME t_kit2 COMMAND ${CMAKE_COMMAND} -E echo kit2-ran)
set_tests_properties(t_kit1 t_kit2 PROPERTIES FIXTURES_REQUIRED kit LABELS kit)
add_test(NAME t_kit_serial COMMAND ${CMAKE_COMMAND} -E echo kit-serial-ran)
set_tests_properties(t_kit_serial PROPERTIES RUN_SERIAL ON FIXTURES_REQUIRED kit)
add_test(NAME t_kit2_setup COMMAND ${CMAKE_COMMAND} -E echo kit2-setup-ran)
set_tests_properties(t_kit2_setup PROPERTIES FIXTURES_SETUP kit2 FIXTURES_REQUIRED kit)
add_test(NAME t_kit3 COMMAND ${CMAKE_COMMAND} -E echo kit3-ran)
set_tests_properties(t_kit3 PROPERTIES FIXTURES_REQUIRED kit2)
add_test(NAME t_skip COMMAND ${CMAKE_COMMAND} -P ${CMAKE_SOURCE_DIR}/skip.cmake)
set_tests_properties(t_skip PROPERTIES SKIP_REGULAR_EXPRESSION "skip-this")
''',
    'pass.cmake': 'file(READ ${IN} t)\nmessage("read: ${t}")\n',
    'fail.cmake': 'message(FATAL_ERROR "this test fails")\n',
    'skip.cmake': 'message("skip-this")\n',
    'indir.cmake': 'file(READ ${DIR}/made2.txt t)\nmessage("read: ${t}")\n',
    'golden.cmake': '''file(READ ${GOT} got)
if(ACCEPT)
    file(WRITE ${EXPECTED} "${got}")
endif()
file(READ ${EXPECTED} want)
if(NOT got STREQUAL want)
    message(FATAL_ERROR "differs from ${EXPECTED}")
endif()
''',
    'a.txt': 'a\n', 'b.txt': 'new\n', 'golden/t_golden.out': 'old\n', 'made.in': 'm\n',
}


def sh(*cmd, cwd=None):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit('setup failed: %s: %s' % (' '.join(cmd), (r.stderr or r.stdout).strip()[-400:]))
    return r.stdout


def write(repo, name, text):
    path = os.path.join(repo, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', newline='\n') as f:
        f.write(text)


# CMake's and CTest's parallel levels: none from the shell this runs in, only those a case gives
JOB_VARS = ('CMAKE_BUILD_PARALLEL_LEVEL', 'CTEST_PARALLEL_LEVEL')


def tool(build, *args, env=None):
    e = {k: v for k, v in os.environ.items() if k not in JOB_VARS}
    e.update(env or {})
    r = subprocess.run([sys.executable, TOOL, '--build', build] + list(args), capture_output=True, text=True, env=e)
    return r.returncode, r.stdout + r.stderr


def case(name, got_rc, out, want_rc, *wants, absent=()):
    global bad
    why = []
    if got_rc != want_rc:
        why.append('exit %d, not %d' % (got_rc, want_rc))
    why += ['no "%s"' % w for w in wants if w not in out]
    why += ['"%s" printed' % w for w in absent if w in out]
    if why:
        bad += 1
        print('FAIL %s: %s\n%s' % (name, '; '.join(why), out.strip()[-1200:]))


def configure(repo, build, *keys):
    sh(CMAKE, '-S', repo, '-B', build, '-G', 'Ninja', '-DCMAKE_MAKE_PROGRAM=' + NINJA, *keys)


def main():
    global bad
    if not CMAKE or not NINJA:
        print('test-run-tests: needs cmake and ninja (got %s, %s)' % (CMAKE, NINJA))
        return 1
    with tempfile.TemporaryDirectory(prefix='xspe-run-tests-') as top:
        repo, build, shared = (os.path.join(top, n) for n in ('repo', 'build', 'shared'))
        os.makedirs(shared)
        for n, t in FILES.items():
            write(repo, n, t)
        sh('git', 'init', '-q', repo)
        sh('git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'add', '.')
        sh('git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'one')

        # the tree's own caches: refused, unless asked for
        configure(repo, build)
        rc, out = tool(build, '-R', '^t_pass$')
        case('the user\'s caches', rc, out, 0, '1 of 1 passed')
        configure(repo, build, '-DXSPE_CTIL_CACHE=BUILD')
        rc, out = tool(build, '-R', '^t_pass$')
        case('own caches', rc, out, 2, 'keeps its own', 'XSPE_CTIL_CACHE')
        rc, out = tool(build, '--local-cache', '-R', '^t_pass$')
        case('own caches allowed', rc, out, 0, '1 of 1 passed')

        configure(repo, build, '-DXSPE_CTIL_CACHE=' + shared, '-DXSPE_SEARCH_CACHE=' + shared)
        rc, out = tool(build)
        case('no selection', rc, out, 2, 'give one selection')
        rc, out = tool(build, '-R', 't_', '-L', 'bad')
        case('two selections', rc, out, 2, 'give one selection')
        rc, out = tool(build, 't_nothere')
        case('a name that is not a test', rc, out, 2)
        rc, out = tool(build, '-R', '^t_pass$')
        case('-R one test', rc, out, 0, '1 test(s): t_pass', '1 of 1 passed', absent=('t_fail',))
        rc, out = tool(build, '-L', 'bad')
        case('-L a failing test', rc, out, 1, '1 test(s): t_fail', 'did not pass: t_fail')
        rc, out = tool(build, '--dry-run', 't_made')
        case('the target a test reads', rc, out, 0, 'targets: ', 'made', absent=('$ ', 'targets: all'))
        rc, out = tool(build, '--dry-run', 't_label')
        case('the target a test names (build:made2)', rc, out, 0, 'targets: made2', absent=('$ ', 'targets: all'))
        rc, out = tool(build, 't_label')
        case('a test that names its target passes, the target built', rc, out, 0, '--target made2', '1 of 1 passed')
        rc, out = tool(build, 't_made', 't_pass')
        case('built, then run', rc, out, 0, '--target', '2 of 2 passed')

        rc, out = tool(build, '-j', '4', 't_pass', 't_serial1', 't_serial2')
        case('one -j budget for both kinds', rc, out, 1, 'up to 2 at once, the others at -j 2')
        # without -j: CMAKE_BUILD_PARALLEL_LEVEL set, no -j to the build or ctest (ctest reads CTEST_PARALLEL_LEVEL
        # itself) and its value the RUN_SERIAL budget; CTEST_PARALLEL_LEVEL alone is not read; a bad value refused;
        # -j still goes to both
        def steps(out, tool_word):
            return [l for l in out.splitlines() if l.startswith('run-tests: $ ') and tool_word in l]

        rc, out = tool(build, 't_made', 't_pass', 't_serial1', 't_serial2',
                       env={'CMAKE_BUILD_PARALLEL_LEVEL': '4', 'CTEST_PARALLEL_LEVEL': '4'})
        case('CMAKE_BUILD_PARALLEL_LEVEL as the budget', rc, out, 1, 'jobs: CMAKE_BUILD_PARALLEL_LEVEL=4: no -j',
             "up to 2 at once, the others at ctest's own CTEST_PARALLEL_LEVEL", 'did not pass: t_serial2')
        if not steps(out, '--target') or any('--parallel' in l for l in steps(out, '--target')) or \
                not steps(out, '--output-junit') or any(' -j ' in l for l in steps(out, '--output-junit')):
            bad += 1
            print('FAIL with CMAKE_BUILD_PARALLEL_LEVEL, the build or ctest gets a -j:\n%s' % out)
        rc, out = tool(build, 't_made', 't_pass', env={'CTEST_PARALLEL_LEVEL': '3'})
        case('CTEST_PARALLEL_LEVEL alone is not read: the CPUs', rc, out, 0,
             'jobs: %d, the CPUs' % (os.cpu_count() or 1), '--parallel', '2 of 2 passed')
        if not steps(out, '--output-junit') or not all(' -j ' in l for l in steps(out, '--output-junit')):
            bad += 1
            print('FAIL with CTEST_PARALLEL_LEVEL alone, a ctest gets no -j:\n%s' % out)
        rc, out = tool(build, '-j', '3', 't_made', 't_pass',
                       env={'CMAKE_BUILD_PARALLEL_LEVEL': '5', 'CTEST_PARALLEL_LEVEL': '5'})
        case('-j over the variables', rc, out, 0, 'jobs: -j 3', '--parallel 3', ' -j 3 ', '2 of 2 passed')
        rc, out = tool(build, '-R', '^t_pass$', env={'CMAKE_BUILD_PARALLEL_LEVEL': 'x'})
        case('a CMAKE_BUILD_PARALLEL_LEVEL that is no number', rc, out, 2,
             "CMAKE_BUILD_PARALLEL_LEVEL='x' is not a whole number of jobs from 1")

        rc, out = tool(build, '-L', 'serial')
        case('their fixture set up once', rc, out, 1, 'the setups of their fixtures, once: t_setup')
        runs = len(re.findall(r'Test +#[0-9]+: t_setup ', out))
        if runs != 1:
            bad += 1
            print('FAIL the fixture set up %d times, not once:\n%s' % (runs, '\n'.join(l for l in out.splitlines() if 't_setup' in l or '$ ' in l)))
        case('RUN_SERIAL tests, each in a ctest of its own', rc, out, 1, 'with RUN_SERIAL, each in a ctest of its own',
             "-R '^(t_serial1)$'", "-R '^(t_serial2)$'", 'did not pass: t_serial2', absent=("-R '^(t_serial1|t_serial2)$'",))
        # a fixture whose setup fails: named once as the cause, with the tests it held back, each counted as not
        # passed and none listed as a failure of its own; a test beside them that passed is not among them
        held = 'fixture kit failed (its setup t_kit_setup did not pass): '
        rc, out = tool(build, 't_kit1', 't_kit2', 't_pass')
        case('a failed fixture, its setup not selected', rc, out, 1,
             held + '2 test(s) not run because of it: t_kit1 t_kit2',
             '2 of 3 did not pass: 2 not run because a fixture failed (above)',
             absent=('did not pass: t_kit', 't_pass;', 'kit1-ran', 'of 3 passed'))
        rc, out = tool(build, '-L', 'kit')
        case('a failed fixture, its setup selected', rc, out, 1,
             held + '2 test(s) not run because of it: t_kit1 t_kit2',
             '3 of 3 did not pass: t_kit_setup; 2 not run because a fixture failed (above)')
        if out.count('fixture kit failed') != 1:
            bad += 1
            print('FAIL the failed fixture is said %d times, not once:\n%s' % (out.count('fixture kit failed'), out))
        # a RUN_SERIAL test runs in a ctest that skips the setups (-FS): it is not run when its setup did not pass
        rc, out = tool(build, 't_kit_serial', 't_pass')
        case('a failed fixture, a RUN_SERIAL test that needs it', rc, out, 1,
             'the setups of their fixtures, once: t_kit_setup',
             held + '1 test(s) not run because of it: t_kit_serial',
             '1 of 2 did not pass: 1 not run because a fixture failed (above)',
             absent=("-R '^(t_kit_serial)$'", 'kit-serial-ran'))
        # through a second fixture whose setup needs the failed one: the cause is the first
        rc, out = tool(build, 't_kit3', 't_kit1')
        case('a failed fixture, through another fixture', rc, out, 1,
             held + '2 test(s) not run because of it: t_kit1 t_kit3',
             '2 of 2 did not pass: 2 not run because a fixture failed (above)', absent=('fixture kit2 failed',))
        rc, out = tool(build, 't_skip', 't_pass')
        case('a skipped test', rc, out, 0, '1 skipped, neither passed nor failed: t_skip (SKIP_REGULAR_EXPRESSION',
             '1 of 2 passed')

        rc, out = tool(build, '-L', 'golden')
        case('a stale golden', rc, out, 1, 'did not pass: t_golden')
        rc, out = tool(build, '--accept', '-L', 'golden')
        with open(os.path.join(repo, 'golden', 't_golden.out')) as f:
            written = f.read()
        case('--accept', rc, out, 0, 'goldens changed: golden/t_golden.out', '1 of 1 passed')
        if written != 'new\n':
            bad += 1
            print('FAIL --accept: the golden holds %r' % written)
        with open(os.path.join(build, 'CMakeCache.txt')) as f:
            if 'XSPE_ACCEPT:BOOL=OFF' not in f.read():
                bad += 1
                print('FAIL --accept: the tree is not configured back to XSPE_ACCEPT=OFF')
        # a selected test whose command passes no -DACCEPT=ON cannot write a golden: named, one line each
        rc, out = tool(build, '--accept', 't_golden', 't_pass')
        case('--accept names a test that cannot write its golden', rc, out, 0, 'goldens changed: none',
             "run-tests: --accept cannot write t_pass's golden: its test does not pass the golden args "
             "(see tests/golden.cmake)", '2 of 2 passed', absent=("cannot write t_golden's",))

        # a commit range: the tests it reaches, and only them
        sh('git', '-C', repo, 'checkout', '-q', '--', 'golden')
        write(repo, 'a.txt', 'a2\n')
        sh('git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qam', 'two')
        rc, out = tool(build, '--dry-run', 'HEAD~1..HEAD')
        case('a range', rc, out, 0, '2 test(s): t_pass t_serial1', absent=('t_fail', 't_golden'))
    if bad == 0:
        print('test-run-tests: OK')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
