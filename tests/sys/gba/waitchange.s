@ SPDX-License-Identifier: GPL-3.0-or-later
@ gba_wait_change's cartridge (tests/sys/gba/tests.cmake): the cartridge's wait states (WAITCNT) are changed between two
@ runs of the same code, which a recompiler has translated and priced by then. A Thumb loop in the cartridge with a load
@ in it, which an interpreted step runs, is timed by timer 0 for 1000 and for 2000 passes; the difference is 1000 passes
@ alone. By the CPU's manual a pass is 2 fetches out of sequence (the loop's first after the branch, the one behind the
@ load), 5 in sequence (two of them the taken branch's), and 2 cycles for the load's data in IWRAM and its end:
@   00h  WAITCNT 0000h, 5 and 3 cycles a fetch: 27 a pass, 27000 (6978h)
@   04h  WAITCNT 0014h, 4 and 2 cycles: 20 a pass, 20000 (4E20h)
@   08h  the same value written again: 20000
@   0Ch  WAITCNT 0000h again: 27000
@   10h  WAITCNT 0010h, 5 and 2 cycles: 22 a pass, 22000 (55F0h)
@ and with the cartridge's prefetch unit on (bit 14). From the branch on: the target's fetch out of sequence starts the
@ unit, and each further opcode is there a sequential fetch's time after the one before; a fetch ends when its opcode is
@ there, a cycle after its start at the least. The load's 2 cycles pass while the unit reads:
@   14h  WAITCNT 4014h: 4 + 2 for the pipeline, 2 for the load's fetch, 2 for the load, 1, 1, 2, 2: 16 a pass, 16000 (3E80h)
@   18h  WAITCNT 0014h, the unit off again: 20000
@   1Ch  WAITCNT 4000h: 5 + 3, 3, 2, 1, 3, 3, 3: 23 a pass, 23000 (59D8h)
@   20h  still under 4000h, a loop of multiplies whose multipliers change, 1000 passes: gba_rec_same compares it, run
@        natively and interpreted, for what a multiply takes while the unit reads depends on its place
@   24h  WAITCNT 0000h, a loop that goes from Thumb to ARM and back by BX, each time to the very next address: a branch
@        taken all the same. 2 x 3 for the pipeline, 5 + 3; 2 x 6, 8 + 6; 2 x 3, 5 + 3: 54 a pass, 500 passes 27000 (6978h)
@   28h  the same loop before that, under WAITCNT 4000h still, for gba_rec_same
@   2Ch  600D600Dh at the end
        .syntax unified
        .arm
        .text
start:
        b       main
        .space  0xA0 - (. - start)
        .ascii  "XSPEWAITCHNG"          @ A0h: the title
        .ascii  "XSPE"                  @ ACh: the game code
        .ascii  "01"                    @ B0h: the maker code
        .byte   0x96, 0, 0              @ B2h: the fixed byte, the unit, the device
        .space  7
        .byte   0                       @ BCh: the version
        .byte   0x1B                    @ BDh: -(the sum of A0h-BCh) - 19h
        .space  2
main:
        ldr     r11, =0x03000000        @ the results
        ldr     r10, =0x04000200        @ WAITCNT is at +4
        ldr     r9, =0x08000000 + (waits - start)
        mov     r7, #0
1:      ldrh    r0, [r9, r7]
        strh    r0, [r10, #4]
        ldr     r0, =1000
        mov     lr, pc                  @ no BL: it needs a linker
        b       timed
        mov     r6, r0
        ldr     r0, =2000
        mov     lr, pc                  @ no BL: it needs a linker
        b       timed
        sub     r0, r0, r6
        str     r0, [r11, r7, lsl #1]
        add     r7, r7, #2
        cmp     r7, #16
        bne     1b
        ldr     r8, =0x08000001 + (multiplies - start)
        ldr     r0, =1000
        mov     lr, pc                  @ no BL: it needs a linker
        b       timed_there
        str     r0, [r11, #0x20]
        ldr     r8, =0x08000001 + (switching - start)
        ldr     r0, =500
        mov     lr, pc
        b       timed_there
        str     r0, [r11, #0x28]
        mov     r0, #0
        strh    r0, [r10, #4]
        ldr     r0, =500
        mov     lr, pc
        b       timed_there
        mov     r6, r0
        ldr     r0, =1000
        mov     lr, pc
        b       timed_there
        sub     r0, r0, r6
        str     r0, [r11, #0x24]
        ldr     r0, =0x600D600D
        str     r0, [r11, #0x2C]
2:      b       2b

@ R0 passes of the loop, or of the one at R8 -> the cycles timer 0 counted
timed:
        ldr     r8, =0x08000001 + (loop - start)
timed_there:
        ldr     r1, =0x04000100
        ldr     r2, =0x00800000
        ldr     r3, =0x03000100
        mov     r12, lr
        mov     r4, #0
        str     r4, [r1]
        str     r2, [r1]                @ from 0, a tick a cycle
        mov     lr, pc
        bx      r8
        ldrh    r0, [r1]
        str     r4, [r1]
        bx      r12
        .ltorg
waits:  .hword  0x0000, 0x0014, 0x0014, 0x0000, 0x0010, 0x4014, 0x0014, 0x4000

        .thumb
        .balign 4
loop:   ldr     r2, [r3]
        adds    r4, r4, r2
        adds    r5, r5, #1
        subs    r0, r0, #1
        bne     loop
        movs    r4, #0
        bx      lr

        .balign 4
multiplies:
        lsls    r5, r0, #7
        lsls    r6, r0, #17
        muls    r5, r0, r5
        muls    r6, r0, r6
        adds    r2, r5, r6
        muls    r6, r5, r6
        muls    r5, r6, r5
        muls    r2, r5, r2
        muls    r2, r6, r2
        ldr     r4, [r3]
        muls    r4, r2, r4
        subs    r0, r0, #1
        bne     multiplies
        movs    r4, #0
        bx      lr

        .balign 4
switching:
        adds    r5, r5, r4
        bx      pc                      @ at 2 past a word: to the word behind it
        .arm
        add     r2, pc, #1
        bx      r2                      @ to the next address, in Thumb
        .thumb
        subs    r0, r0, #1
        bne     switching
        bx      lr
