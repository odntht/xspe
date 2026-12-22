@ SPDX-License-Identifier: GPL-3.0-or-later
@ fwset7.s - nds_cold_settings' ARM7 BIOS (mkcold.cmake), 16 KiB at 0: our own code. It counts up, over SPI, a byte
@ of the user settings (3FE64h), the first byte of the area kept (3FA00h) and the two before it that are not (3F9FFh,
@ 100h), and leaves at 02000000h:
@   80h  the byte at 3FE64h before, 84h the one at 3F9FFh, 88h the one at 3FA00h, 8Ch the one at 100h
@   90h  the byte at 3FE64h after a write with no write enable: as before
@   94h  the status after write enable: 02h
@   98h  the status after the write: 00h, the latch cleared
@   9Ch  the byte at 3FE64h after a second write with no write enable: the first write's
@   A0h  600D600Dh
@ Then with OFF=1 it turns the power off (power chip register 0, bit 6), else it loops.
        .syntax unified
        .arm
        .text
        .macro  call to                 @ the program is not linked: no bl
        mov     lr, pc
        b       \to
        .endm
        b       reset                   @ 00h reset
        .org    0x20
reset:  mov     r9, #0x02000000
        ldr     r11, =0x040001C0        @ SPICNT, +2 SPIDATA
        ldr     r6, =0x3FE64
        call    read
        str     r4, [r9, #0x80]
        add     r7, r4, #1              @ the settings byte's new value
        mov     r8, r7
        ldr     r6, =0x3F9FF
        call    read
        str     r4, [r9, #0x84]
        ldr     r6, =0x3FA00
        call    read
        str     r4, [r9, #0x88]
        mov     r6, #0x100
        call    read
        str     r4, [r9, #0x8C]
        ldr     r6, =0x3FE64
        mov     r7, #0xEE
        call    write
        call    read
        str     r4, [r9, #0x90]
        call    enable
        call    status
        str     r4, [r9, #0x94]
        mov     r7, r8
        call    write
        call    status
        str     r4, [r9, #0x98]
        mov     r7, #0xEE
        call    write
        call    read
        str     r4, [r9, #0x9C]
        ldr     r6, =0x3F9FF
        call    count
        ldr     r6, =0x3FA00
        call    count
        mov     r6, #0x100
        call    count
        ldr     r0, =0x600D600D
        str     r0, [r9, #0xA0]
        .if     OFF
        ldr     r0, =0x8800             @ on, the power chip, held
        strh    r0, [r11]
        mov     r0, #0                  @ register 0
        call    spi
        mov     r0, #0x40               @ off
        call    spi
        .endif
1:      b       1b

count:  mov     r10, lr                 @ the byte at r6 one up
        call    read
        add     r7, r4, #1
        call    enable
        call    write
        mov     pc, r10

read:   mov     r5, lr                  @ the flash's byte at r6 into r4
        mov     r0, #0x03
        call    command
        mov     r0, #0
        call    spi
        mov     r4, r0
        b       done

write:  mov     r5, lr                  @ the byte r7 to the flash at r6
        mov     r0, #0x0A
        call    command
        mov     r0, r7
        call    spi
        b       done

enable: mov     r5, lr
        call    select
        mov     r0, #0x06
        call    spi
        b       done

status: mov     r5, lr                  @ into r4
        call    select
        mov     r0, #0x05
        call    spi
        mov     r0, #0
        call    spi
        mov     r4, r0

done:   mov     r0, #0                  @ the chip select up
        strh    r0, [r11]
        mov     pc, r5

select: ldr     r0, =0x8900             @ on, the firmware, held
        strh    r0, [r11]
        mov     pc, lr

command:                                @ the command r0 and the address r6
        mov     r12, lr
        mov     r3, r0
        call    select
        mov     r0, r3
        call    spi
        mov     r0, r6, lsr #16
        call    spi
        mov     r0, r6, lsr #8
        call    spi
        mov     r0, r6
        call    spi
        mov     pc, r12

spi:    and     r0, r0, #0xFF           @ the byte r0 to the device, its answer into r0
        strh    r0, [r11, #2]
2:      ldrh    r0, [r11]
        tst     r0, #0x80               @ busy
        bne     2b
        ldrh    r0, [r11, #2]
        and     r0, r0, #0xFF
        mov     pc, lr
        .ltorg
        .org    0x4000
