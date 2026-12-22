#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""waits.py: the counts waits.s leaves, from the rule in src/sys/gba/bus.lisp's header (WAITCNT, GBATEK "GBA System
Control"), as the peek lines gba_waits expects. Its own arithmetic: nothing of the kit's is read."""
WAITCNTS = (0x0000, 0x4317, 0x0004, 0x0018, 0x00E1, 0x0702, 0x03FF, 0x07FF)
ADDRESSES = (0x02000100, 0x03000100, 0x06000100, 0x08000200, 0x0A000200, 0x0C000200, 0x08020000, 0x0E000000)
FIRST = (4, 3, 2, 8)


def cost(waitcnt, size, a, after):
    """the cycles of an access of SIZE bytes at A, the access before it having ended at AFTER"""
    page = a >> 24
    if page == 2:
        return 6 if size == 4 else 3
    if page in (5, 6):
        return 2 if size == 4 else 1
    if 8 <= page <= 13:
        ws = (page - 8) // 2
        first = FIRST[waitcnt >> (2 + 3 * ws) & 3]
        second = 1 if waitcnt >> (4 + 3 * ws) & 1 else (2, 4, 8)[ws]
        c = 1 + (second if a == after and a & 0x1FFFF else first)
        return c + 1 + second if size == 4 else c
    if page in (14, 15):
        return 1 + FIRST[waitcnt & 3]
    return 1


class Unit:
    """the cartridge's prefetch unit (WAITCNT bit 14) a cycle at a time, for A32 code: it holds up to 4 words of code and
    reads the next while there is room"""

    def __init__(self, waitcnt):
        self.w, self.t, self.reads, self.held, self.left = waitcnt, 0, False, 0, 0

    def pass_cycles(self, n):
        for _ in range(n):
            self.t += 1
            if self.reads and self.held < 4:
                self.left -= 1
                if self.left == 0:
                    self.held, self.left = self.held + 1, self.word

    def fetch(self, pc):
        if not self.reads:
            self.pass_cycles(cost(self.w, 4, pc, 0))
            self.word = cost(self.w, 4, pc, pc)
            self.reads, self.held, self.left = True, 0, self.word
        elif self.held:
            self.held -= 1
            self.pass_cycles(1)
        else:
            self.pass_cycles(self.left)
            self.held = 0

    def data(self, size, a, after):
        if a >> 24 >= 8:                # the unit stops; an access of a halfword of its that ends just now holds the bus
            if self.reads and self.held < 4 and self.left in (1, self.word // 2 + 1):
                self.t += 1
            self.reads = False
        self.pass_cycles(cost(self.w, size, a, after))


def count(waitcnt, a, pc):
    """timer 0's count when it is read, PC the address of the instruction after its start's store: that store at
    cycle 0 gives its first count at cycle 2 (src/sys/gbads/timers.lisp's header)"""
    if waitcnt & 0x4000:
        return count_with_unit(waitcnt, a, pc)
    t, after = -2, 0x04000104
    words = [a + 4 * k for k in range(4)]
    for loads in ([(2, a)], [(4, a)], [(4, w) for w in words], [(2, 0x04000100)]):
        for size, at in [(4, pc)] + loads:
            t += cost(waitcnt, size, at, after)
            after = at + size
        t += 1  # a load's internal cycle [ARM7TDMITRM], after its last access
        pc += 4
    return t - 1  # the last load reads the timer before its own


def count_with_unit(waitcnt, a, pc):
    """the same with the prefetch unit on, from the instruction after the load of A from the cartridge, which stopped it:
    MOV, STR, MOV and STRH, whose store is the timer's start"""
    u = Unit(waitcnt)
    for k, store in enumerate((None, (4, 0x04000100), None, (2, 0x04000102))):
        u.fetch(pc - 16 + 4 * k)
        if store:
            u.data(*store, 0)
    start = u.t + 2
    for loads in ([(2, a)], [(4, a)], [(4, a + 4 * k) for k in range(4)], [(2, 0x04000100)]):
        u.fetch(pc)
        after = 0
        for size, at in loads:
            u.data(size, at, after)
            after = at + size
        read = u.t
        u.pass_cycles(1)                # a load's internal cycle
        pc += 4
    return read - start


def peeks(pc):
    folds, rows = [], []
    for w in WAITCNTS:
        h, row = 0, [count(w, a, pc) for a in ADDRESSES]
        for c in row:
            h = (31 * h + c) & 0xFFFFFFFF
        folds.append(h)
        rows.append(row)
    return folds + rows[0] + [0x600D600D]


if __name__ == '__main__':
    for k, v in enumerate(peeks(0x0800012C)):
        print('peek %08X %08X' % (0x03000000 + 4 * k, v))
