@ SPDX-License-Identifier: GPL-3.0-or-later
@ save7.s - nds_save_file's ARM7 program (mkcard.cmake), at 02380000h: our own code, no game content. It counts its
@ runs in the byte 0010h of the card's save memory (ABYTES address bytes, 2 by default; WR its write command, 02h by
@ default) and leaves at 02300000h:
@   00h  the count, 1 when the memory is new (FFh there)
@   04h  600D600Dh, once it is written
        .syntax unified
        .arm
        .text
        .ifndef ABYTES
        .set    ABYTES, 2
        .endif
        .ifndef WR
        .set    WR, 2
        .endif
start:
        ldr     r9, =0x02300000
        ldr     r8, =0x040001A0         @ AUXSPICNT, +2 AUXSPIDATA
        mov     r5, #0x03               @ read
        mov     lr, pc
        b       command
        mov     r1, #0xA000             @ the last byte: the chip select not held
        mov     r0, #0
        mov     lr, pc
        b       byte
        cmp     r0, #0xFF
        moveq   r0, #0
        add     r4, r0, #1
        mov     r1, #0xA000
        mov     r0, #0x06               @ writes on
        mov     lr, pc
        b       byte
        mov     r5, #WR                 @ write
        mov     lr, pc
        b       command
        mov     r1, #0xA000
        mov     r0, r4
        mov     lr, pc
        b       byte
        str     r4, [r9]
        ldr     r0, =0x600D600D
        str     r0, [r9, #4]
1:      b       1b

command:                                @ the command r5 at the address 0010h
        mov     r7, lr
        ldr     r1, =0xA040
        mov     r0, r5
        mov     lr, pc
        b       byte
        .rept   ABYTES - 1
        mov     r0, #0
        mov     lr, pc
        b       byte
        .endr
        mov     r0, #0x10
        mov     lr, pc
        b       byte
        mov     pc, r7

byte:   strh    r1, [r8]                @ the byte r0 with AUXSPICNT r1, the answer into r0
        strh    r0, [r8, #2]
2:      ldrh    r0, [r8]
        tst     r0, #0x80               @ busy
        bne     2b
        ldrh    r0, [r8, #2]
        and     r0, r0, #0xFF
        mov     pc, lr
        .ltorg
