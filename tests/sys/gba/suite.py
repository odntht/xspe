#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The timing tests of mGBA's test suite ([MGBASUITE], a ROM given by its path) on the gba machine, recompiled and
interpreted: how many of their placements take the cycles a console took, by group. A placement is a test run from one
memory as ARM or Thumb code: the cartridge under four settings of WAITCNT, each with its prefetch unit off and on,
EWRAM and IWRAM. A timer starts right before what is timed, and its start is an event: no recompiled block runs across
one, so the recompiled run steps the first timed instructions too, and gba_idle and gba_rec_same (tests.cmake) are what
times blocks. The suite's menu is worked by the control mode, and its results are read from a save state: the
failures it writes to the save memory, and the total on its screen.

RIGHT is what our kit gets right. A group that differs fails, a better one too, so that the numbers here stay true.
The save memory's 32 KiB hold no more than so many failures, and the tests past the text's end are of the last group
(dma) alone: that group is the total less the others.

usage: suite.py KIT SUITE.gba OUT_DIR
"""

import pathlib
import re
import struct
import subprocess
import sys

# group: (its tests' names, how many, their placements with the prefetch unit off, with it on), as the suite has them
GROUPS = {
    'loads, stores': (r'Calibration|nop( / nop)?$|.*\b(ldr|ldrh|str|strh|ldmia|stmia)\b', 44, 456, 304),
    'multiplies': (r'(mul|mla|[su]mull|[su]mlal) ', 60, 420, 280),
    'branches': (r'(nop ; )?b pc$|bx$|Trivial loop$|C loop$', 5, 60, 40),
    'bios': (r'BIOS |CpuSet$', 7, 84, 56),
    'dma': (r'(Trivial|Short) DMA', 16, 192, 128),
}
# group: right with the unit off, with it on (dma: both together)
RIGHT = {
    'loads, stores': (456, 304),
    'multiplies': (420, 280),
    'branches': (60, 40),
    'bios': (0, 0),
    'dma': (160,),
}
SAVE_PAGES = range(0xE000, 0xE008)      # the save memory's, 4 KiB each, at 0E000000h


def commands():
    def press(button):
        return ['press ' + button, 'run 4', 'release ' + button, 'run 4']
    return ['run 200'] + press('down') + ['run 10'] + press('down') + ['run 10'] + press('circle') + [
        'run 700', 'save suite.state', 'quit']


def results(state):
    """-> the text in the save memory of a save state (each page after its number), and the screen's (right, all)"""
    title = b'Game Boy Advance Test Suite\n===\n'
    at = state.find(struct.pack('<I', SAVE_PAGES[0]) + title)
    if at < 0:
        raise SystemExit('the save memory in the state holds no text of the suite')
    text = b''
    for page in SAVE_PAGES:
        if state[at:at + 4] != struct.pack('<I', page):
            break
        text += state[at + 4:at + 4 + 4096]
        at += 4 + 4096
    total = re.search(rb'Timing tests\0* *(\d+)/(\d+)', state)
    if not total or int(total[2]) != sum(off + on for _, _, off, on in GROUPS.values()):
        raise SystemExit('the screen in the state shows no total of the timing tests')
    return text.split(b'\0')[0].decode('latin-1'), int(total[1])


def count(text, total):
    tests = re.split(r'^Timing test: ', text, flags=re.M)[1:]
    if len(text) >= 32768 - 128:
        tests.pop()                     # the text may end in the middle of it
    right, seen = {g: [off, on] for g, (_, _, off, on) in GROUPS.items()}, dict.fromkeys(GROUPS, 0)
    for test in tests:
        name, _, lines = test.partition('\n')
        group = next((g for g, (names, _, _, _) in GROUPS.items() if re.match(names, name)), None)
        if group is None:
            raise SystemExit('a test of no group: %s' % name)
        seen[group] += 1
        for unit in re.findall(r'^(?:ARM|Thumb)/\S+(?: (\S{3}))?: Got .*: FAIL$', lines, re.M):
            right[group][unit.startswith('P')] -= 1
    short = [g for g, (_, tests, _, _) in GROUPS.items() if g != 'dma' and seen[g] != tests]
    if short:
        raise SystemExit('%d of 2020 placements right; the save memory was full of failures before the last tests of %s'
                         % (total, ', '.join(short)))
    right = {g: tuple(n) for g, n in right.items()}
    right['dma'] = (total - sum(sum(n) for g, n in right.items() if g != 'dma'),)
    return right


def main():
    kit, rom, out = sys.argv[1], pathlib.Path(sys.argv[2]).resolve(), pathlib.Path(sys.argv[3])
    failed = False
    for way, option in (('recompiled', []), ('interpreted', ['--interp'])):
        folder = out / way
        folder.mkdir(parents=True, exist_ok=True)
        run = subprocess.run([kit, '--headless', '--no-gpu', '--deterministic', '--audio', 'none', '--input-dev', 'none',
                              '--control'] + option + [str(rom)], cwd=folder, input='\n'.join(commands()) + '\n',
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=300)
        if run.returncode:
            raise SystemExit('%s: the kit ended with %d:\n%s' % (way, run.returncode, run.stdout[-1500:]))
        text, total = results((folder / 'suite.state').read_bytes())
        (folder / 'failures.txt').write_text(text)
        got = count(text, total)
        print('%s: %d of 2020 placements right' % (way, total))
        for group, n in got.items():
            _, _, off, on = GROUPS[group]
            says = ('%d of %d' % (n[0], off + on) if group == 'dma' else
                    '%d of %d with the prefetch unit off, %d of %d with it on' % (n[0], off, n[1], on))
            if n != RIGHT.get(group):
                failed = True
                says += ': NOT the %s in suite.py' % (RIGHT.get(group),)
            print('  %-14s %s' % (group, says))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
