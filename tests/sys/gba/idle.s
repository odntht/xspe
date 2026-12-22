@ SPDX-License-Identifier: GPL-3.0-or-later
@ gba_idle's cartridge (tests/sys/gba/tests.cmake): the CPU's internal cycles that mGBA's suite does not time
@ (src/isa/arm/a32/cycles.lisp), by timer 0, from its start to its read: in IWRAM, where a fetch and an access take one
@ cycle each, the count is the cycles of the instructions between the two (waits.py says why). A timer's start is an
@ event two cycles later, and no recompiled block runs across an event: eight instructions of a cycle each come first,
@ so that the timed one runs in a block. At 03000000h, 8 and:
@   00h  ARM MOV r1, r2, LSL r3: its fetch and an internal cycle: 2
@   04h  Thumb LSLS r1, r3: 2
@   08h  SWP: its fetch, two accesses and an internal cycle: 4
@   0Ch  UMLAL with a multiplier of 4 bytes: its fetch and 4 + 2: 7
@   10h  MULEQ with one of 2 bytes, its condition holding: 1 + 2: 3
@   14h  the same with a condition that fails: its fetch: 1
@   18h  the sum, over 20000 passes of a loop of multiplies whose multipliers change, of timer 0's reads and of a word
@        that DMA1 writes at each horizontal blank, read right after three multiplies: what the interpreter sums
@        (gba_rec_same). A cycle's difference in any pass gives another number, and so does a blank that comes in the
@        multiplies' last cycles and is not seen by the read after them
@   1Ch  600D600Dh at the end
        .syntax unified
        .arm
        .text
start:
        b       main
        .space  0xA0 - (. - start)
        .ascii  "XSPEIDLE    "          @ A0h: the title
        .ascii  "XSPE"                  @ ACh: the game code
        .ascii  "01"                    @ B0h: the maker code
        .byte   0x96, 0, 0              @ B2h: the fixed byte, the unit, the device
        .space  7
        .byte   0                       @ BCh: the version
        .byte   0xD2                    @ BDh: -(the sum of A0h-BCh) - 19h
        .space  2
main:
        ldr     r0, =0x08000000 + (timed - start)       @ the timed code to IWRAM, by DMA3
        ldr     r1, =0x03001000
        ldr     r2, =0x84000000 + (timed_end - timed) / 4
        ldr     r3, =0x040000D4
        stmia   r3, {r0, r1}
        str     r2, [r3, #8]
        bx      r1
        .ltorg

        .balign 4
timed:
        mov     r11, #0x03000000
        mov     r10, #0x04000000
        add     r10, r10, #0x100        @ timer 0
        mov     r9, #0x80
        mov     r8, #0
        mov     r7, #0x03000000
        add     r7, r7, #0x100          @ a word for SWP
        mov     r2, #5
        mov     r3, #3
        .macro  timer_start
        str     r8, [r10]               @ stopped, its reload 0
        strh    r9, [r10, #2]           @ started
        .rept   8
        mov     r0, r0
        .endr
        .endm
        .macro  timer_read at
        ldrh    r5, [r10]
        str     r5, [r11, #\at]
        .endm
        timer_start
        mov     r1, r2, lsl r3
        timer_read 0x00
        timer_start
        swp     r1, r2, [r7]
        timer_read 0x08
        mov     r4, #0x12000000
        timer_start
        umlal   r0, r1, r2, r4
        timer_read 0x0C
        mov     r4, #0x1200
        cmp     r8, #0                  @ Z
        timer_start
        muleq   r1, r2, r4
        timer_read 0x10
        timer_start
        mulne   r1, r2, r4
        timer_read 0x14
        @ the loop: r4 a multiplier that changes, r6 the sum
        mov     r6, #0
        mov     r4, #1
        mov     r12, #20000 & 0xFF00
        orr     r12, r12, #20000 & 0xFF
        mov     r0, #0x04000000
        mov     r1, #0x08000000         @ DMA1SAD: the cartridge, a halfword on at each blank
        str     r1, [r0, #0xBC]
        add     r1, r7, #4
        str     r1, [r0, #0xC0]         @ DMA1DAD: the word after SWP's
        mov     r1, #1
        strh    r1, [r0, #0xC4]
        mov     r1, #0xA200             @ on, at the horizontal blank, repeated, a halfword
        orr     r1, r1, #0x40           @ its destination fixed
        strh    r1, [r0, #0xC6]
        timer_start
1:      eor     r4, r4, r4, lsl #13
        eor     r4, r4, r4, lsr #17
        eor     r4, r4, r4, lsl #5
        mov     r0, r4, asr r3
        mul     r1, r2, r0
        mla     r2, r1, r4, r0
        smull   r0, r1, r2, r0
        ldrh    lr, [r7, #4]
        ldrh    r5, [r10]
        add     r6, lr, r6, ror #31
        add     r6, r6, r5
        tst     r4, #1
        mulne   r2, r1, r4
        umlal   r0, r1, r4, r2
        eor     r2, r2, r0
        subs    r12, r12, #1
        bne     1b
        str     r6, [r11, #0x18]
        mov     r0, #0x04000000
        strh    r8, [r0, #0xC6]         @ DMA1 off
        mov     r2, #0x03000000
        add     r0, r2, #0x1000
        add     r0, r0, #(thumb_timed - timed) & 0xFF00
        add     r0, r0, #((thumb_timed - timed) & 0xFF) + 1
        bx      r0
        .thumb
        .balign 4
thumb_timed:
        mov     r4, r10
        mov     r5, r9
        movs    r0, #0
        movs    r1, #5
        movs    r3, #3
        str     r0, [r4]
        strh    r5, [r4, #2]
        .rept   8
        adds    r3, #0
        .endr
        lsls    r1, r3
        ldrh    r2, [r4]
        mov     r6, r11
        str     r2, [r6, #0x04]
        ldr     r0, good
        str     r0, [r6, #0x1C]
2:      b       2b
        .balign 4
good:
        .word   0x600D600D
timed_end:
