;;;; broadway_start.lisp - Broadway's start for the tests of the lle mode: what Starlet leaves it before it lets it go.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Broadway comes out of a reset with nothing translated, at FFF00100h, where it finds the 16 words at 0D806840h ([MINI]
;;;; powerpc.c writes these six there, and ten zeros). They go on at an address in memory. A program that wants its addresses
;;;; at 80000000h sets the block translations itself, as the code at 3400h here does.

(in-package :sys.gc)

(defun broadway-first-words (pa)
  "the words that take Broadway to the physical address PA, with nothing translated"
  (loop for w in (list (logior #x3C600000 (ash pa -16))       ; lis r3, PA's upper half
                       (logior #x60630000 (logand pa #xFFFF)) ; ori r3, r3, its lower half
                       #x7C7A03A6 #x38600000 #x7C7B03A6       ; mtsrr0 r3; li r3, 0; mtsrr1 r3
                       #x4C000064)                            ; rfi
        for a from #x6840 by 4 do (hw-write32 a w))
  (loop for a from #x6858 below #x6880 by 4 do (hw-write32 a 0)))

(defun put-spr (spr v)
  "the three words of lis r3; ori r3; mtspr SPR, r3 for the value V"
  (list (logior #x3C600000 (ash v -16)) (logior #x60630000 (logand v #xFFFF))
        (logior #x7C6003A6 (ash (logand spr 31) 16) (ash (ash spr -5) 11))))

(defun broadway-start-at (ea)
  "Broadway starts at EA, 8000xxxxh: MEM1 at 80000000h and, uncached with the registers, at C0000000h; MEM2 at 90000000h and
   D0000000h; translation on ([WIIBREW] Memory map)"
  (broadway-first-words #x3400)
  (loop for w in (append (put-spr 1011 #x82000000)            ; HID4: the second four pairs of block translations
                         (put-spr 528 #x80001FFF) (put-spr 529 #x00000002) (put-spr 536 #x80001FFF) (put-spr 537 #x00000002)
                         (put-spr 538 #xC0001FFF) (put-spr 539 #x0000002A)
                         (put-spr 560 #x90001FFF) (put-spr 561 #x10000002) (put-spr 568 #x90001FFF) (put-spr 569 #x10000002)
                         (put-spr 570 #xD0001FFF) (put-spr 571 #x1000002A)
                         (put-spr 26 ea) (put-spr 27 #x2032) (list #x4C000064))
        for a from #x3400 by 4 do (gc-write32 a w)))
