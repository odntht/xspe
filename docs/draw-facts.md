<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# What repeats from draw to draw

What was measured on the processor's side of a draw, and what was tried
to make it cheaper and gained nothing. It is here so that a presenter
that wants a cache, a memo or a second thread for its draws starts from
the counts and not from a guess, and so that nobody builds a dropped idea
again without a new reason.

## Index

* [Where the numbers are from](#where-the-numbers-are-from)
* [What repeats](#what-repeats)
* [What the counts say](#what-the-counts-say)
* [Tried, and gained nothing](#tried-and-gained-nothing)
* [Not known](#not-known)

## Where the numbers are from

ScarletNX, a hand-written recompiler for one console family, measured its
own Vulkan renderer in the last days of November 2026 ([refs.md](refs.md),
[SCARLETNX-DRAWS]). **Nothing on this page was measured in xspe.** The
counts of the first part are facts about what a title sends, and hold for
any presenter of the same title. The times are ScarletNX's code on one
machine: read them against each other, not as what a draw costs here.

| Scene | Title and place | Graphics card | Work a present | Probe |
| --- | --- | --- | --- | --- |
| A | an open world, 80 to 160 s of a fixed route | RX 9070 XT, RADV | 3,500 to 3,800 draws | counts over 600 presents |
| B | the world of a title | RTX 4090 | about 8,700 records | times by phase |
| C | a race that a title plays by itself | RTX 4090, Windows | 6,519 draws | times by phase, 3.91 million draws |

In B and C one thread, which turns guest addresses into Vulkan's objects,
set the frame rate: 21.4 of the 24.4 ms of a present in B, while the card
was busy for 6.9 ms.

## What repeats

**A whole draw does not repeat.** Of scene A's draws, the share whose
host objects (pipeline, sets, offsets, buffers, push constants, dynamic
state, targets and arguments) are all equal to:

| Equal to | Share |
| --- | --- |
| the draw before | 3.1 to 3.7% |
| a draw earlier in the frame | 3.1 to 3.7% |
| any earlier draw, other frames too | 4 to 20% |

**Its parts do.** Each part equal to the same part of the draw before:

| Targets | Pipeline | Push constants | Dynamic state | Index buffer | Vertex buffers | Sets | Arguments | Dynamic offsets |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 96% | 87% | 76 to 79% | 73 to 75% | 64 to 66% | 61 to 63% | 52 to 54% | 50% | 23 to 25% |

**The guest's state, group by group**, met before in the same frame, in
an earlier frame, or never:

| Group | This frame | An earlier frame | New |
| --- | --- | --- | --- |
| vertex format, blending, raster state, targets, viewports | 94 to 100% | 0 to 6% | 0% |
| programs | 90 to 91% | 9 to 10% | 0% |
| storage buffers' places | 79 to 84% | 15 to 20% | 1% |
| texture handles | 74 to 77% | 3.5 to 5% | 18 to 22% |
| index buffer | 64 to 67% | 33 to 36% | 0% |
| vertex buffers | 61 to 66% | 23 to 38% | 0 to 16% |
| constant buffers' addresses and sizes | 9 to 10% | 24 to 64% | 26 to 66% |

**Command memory does not repeat either.** The title records a frame of
34,000 to 36,000 commands and submits it once: 0% of the draws of the
open world came from command memory submitted before, and the order of
the commands alone repeated for 0 to 3.4% of them. In menus it did for 98
to 100%, but a menu has 3 to 130 draws and is not what is slow.

## What the counts say

- **The key is the slot, not the draw.** Each binding keeps the host
  object it resolved to, made again when its own input changes. A memo of
  a whole draw hits for under 5% of them, by the guest's state or by the
  host's objects of the same frame.
- **One part moves: the constants' addresses.** A title puts each object's
  constants at a new place in every frame. Where a renderer copies them
  into a ring, that one part moves the offsets, the push constants and the
  sets as well, so the host's objects repeat less than the guest's state
  did.
- **A translated command buffer has nothing to hit** in such a title.
- **A memo costs a miss of its own.** A lookup waits for memory, 30 to 40
  ns, and the memo's record is one more place to wait for. A memo that hit
  two times in three took 5% off its phase (370 to 351 ns).
- **What gained did less work for a draw, not the same work with cheaper
  checks.** In scene C a draw that goes on from the one before took a
  short way of its own: 482 to 543 ns of set-up in place of 1,481, and the
  thread 11.50 ms a present in place of 12.79.

Where the 2.6 us of a draw in scene B went, before any of it:

| Part | ns | What it is |
| --- | --- | --- |
| stage sets | about 890 | two stages: constants 186, textures 140, storage 73, images and the set 65 each |
| resolve | about 530 | the kept draw state, the fragment program's key (191), the targets |
| binds and recording | about 500 | pipeline, sets, push constants, the draw |
| vertex buffers | about 350 | two streams looked up (226), the prefetches |
| the rest of the set-up | about 200 | indices, the pass |
| storage | about 130 | the ranges that are only read |

## Tried, and gained nothing

The commit is ScarletNX's; its message has the full record. The first
table is of the plan that began with scene B, the second of the one that
began with scene C.

| What was tried | What it gave | Why it went | Commit |
| --- | --- | --- | --- |
| A memo of the answer for each constant or vertex range | 43% kept, no time saved | the kept answer missed the cache as the lookup did | `2b81adb07` |
| Draws kept over from the last frame | the same state 80%, the same place 11%, the same constants under 1% | nothing to keep from one frame to the next | `2b81adb07` |
| A memo of each draw's vertex streams | 61% kept, but the part went from about 306 to 356 ns | its checks and its own miss cost more than what it skipped | `670ef7999` |
| A memo of the checks that a range is still valid | 45% hit; a hit cost 26 ns, a check 29 to 43; 2.4 ms a present in place of 1.9 | slower | `8fbe7cf46` |
| Storage stamps read once a stage, not once a slot | 100 to 107 ns against 100 | no gain | `14eaaee7f` |
| A check of each page of a range, one by one | about 550 cycles a binding, nothing off the set-up | one pass marks and checks a word of pages at a time | `afdef4359` |
| Blocks in place of bits for the pages held | about 4 ns a lookup, about 40 ns a draw, more bytes at each copy | too small | `9dd6a18bb` |
| The device's address kept in a cache | nothing | no gain | `99232cb26` |
| Only the attributes that the program reads | about 5 ns a draw | flickered in 2 of 3 runs, the cause not found | `99232cb26` |
| Constant banks by address alone | set-up 1,647 to about 1,470 ns, but binds and recording 371 to 591 | the sum stayed; it pays only when draws are joined too | `63d551753` |
| The address translation in a table on the card, to spare the CPU | 20 to 30 ns of the 110 that the banks cost | too small while the CPU still checks each bank | `99b88e2c2` |
| The mirror of guest memory filled by the card from imported pages | 87 MB copied a present, then read over the bus | the write tracking does not watch an imported page, so every page held was copied each time | `f0a1518c6` |
| A page copied when it is first held | 0 such pages in 600 presents; about 954 refusals a present stayed | the refusals had another cause | `fc5fa9c25` |
| Pages the CPU wrote copied before the draws | 1,329 of 1,338 tries a present failed | the constants share pages | `f93c762cc` |
| The same for runs with bytes that the card owns | vertices went wild, and the device was lost | bytes left out of the copy were marked as copied | `8097dd67b` |
| A binding's first bytes kept by a copy on the card | the waits moved to the read back: shorter, but twice as many | flickered: another result could land over the draw's; later commits put the order right | `7e57f5dbb` |
| Far fewer submits (one for 4,096) | 0.5 submits a present in place of 13.1 | the set-up of a full draw went up, so no gain | `18fc1f926` |

| What was tried | What it gave | Why it went | Commit |
| --- | --- | --- | --- |
| 16 texture parts kept for a stage, not one | 65% kept in place of 58% | its key cost what it saved | `0f369a9e3` |
| Texture parts kept valid by events, 1,024 a stage | 4,027 of 7,283 sets; the last part alone keeps 4,220 | at most 0.38 ms a present to win, about 0.65 to pay | `400bd07da` |
| A valid texture record skipped by a table on the card | no wrong skip, about 20,400 right ones a present; 170 to 155 ns | the thread rose from 17.30 to 18.04 ms: a set with a skipped slot loses its kept part | `ed1f6bd5f` |
| A resolve kept for each kind of draw | about 0.1 ms a present | the set-up rose by 0.33 ms; the draws it moves were cheap already | `ba0fbba3a` |
| A resolve kept for each entry, checked by generation, then by bytes | none by generation, 7.7% by bytes, about 0.2 ms a present | too small: a state that goes A, B, A has a new generation | `6db7fe76d` |
| The last resolve of each entry, in 128 places | 693,000 draws a window took the kept way in place of 353,000; the thread 16.62 ms against 16.72 | the draws it moved cost about 200 ns before | `3438d8114` |
| The short way for a draw with other textures | about 44,000 draws a run took it | no time saved | `98e4bd487` |
| Each draw's block read back from the upload memory, as a probe | about 3 frames a second | that memory is write-combined: never read it on the CPU | `27ac8e971` |

## Not known

- Whether a title of another machine repeats as these do.
- What the same tries give on a card that shares its memory with the CPU:
  every time above is of a card with memory of its own.
