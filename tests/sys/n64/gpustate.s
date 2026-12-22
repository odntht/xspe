# SPDX-License-Identifier: GPL-3.0-or-later
# n64_gpu_state's cartridge (tests/run/gpustate.cmake): our own code, no console's or game's bytes. It is the boot
# sector itself (IPL3's place, bytes 0x40 to 0xFFF), which runs in the RSP's DMEM at A4000000. The RDP fills the screen,
# then a rectangle in it, once; the program loops. With the RDP drawn on the presenter's device the picture is in no
# RDRAM until something reads it back.
        .set    noreorder
        .text
rom:
        .long   0x80371240, 0x0000000F, 0x80000400, 0x00001444  # the header
        .org    0x40
        lui     $8, 0xA440              # the VI's fourteen registers
        lui     $9, 0xA400
        ori     $9, $9, 0x100           # vi
        li      $10, 14
1:      lw      $11, 0($9)
        sw      $11, 0($8)
        addiu   $9, $9, 4
        addiu   $10, $10, -1
        bnez    $10, 1b
        addiu   $8, $8, 4
        lui     $8, 0xA000              # the RDP's list to RDRAM at 1000
        ori     $8, $8, 0x1000
        lui     $9, 0xA400
        ori     $9, $9, 0x200           # list
        li      $10, 10 * 2             # its words
2:      lw      $11, 0($9)
        sw      $11, 0($8)
        addiu   $9, $9, 4
        addiu   $10, $10, -1
        bnez    $10, 2b
        addiu   $8, $8, 4
        lui     $8, 0xA410              # the DP takes it, once
        li      $9, 0x1000
        sw      $9, 0($8)               # DPC_START
        li      $9, 0x1000 + 10 * 8
        sw      $9, 4($8)               # DPC_END
3:      b       3b
        nop
        .org    0x100                   # vi: 320 x 240, 16-bit, NTSC
        .long   0x00003202, 0x00200000, 320, 2, 0, 0x03E52239, 0x20D, 0xC15, 0x0C150C15, 0x006C02EC, 0x002501FF, 0x000E0204
        .long   0x200, 0x400
        .macro  fill x0, y0, x1, y1, colour
        .long   0xF7000000, \colour * 0x10001
        .long   0xF6000000 | (\x1 * 4) << 12 | \y1 * 4, (\x0 * 4) << 12 | \y0 * 4
        .long   0xE7000000, 0
        .endm
        .org    0x200                   # list: ten commands
        .long   0xFF10013F, 0x00200000  # the colour image: RGBA 5551, 320 wide
        .long   0xED000000, 0x005003C0  # the scissor
        .long   0xEF300000, 0           # fill mode
        fill    0, 0, 319, 239, 0x18C7
        fill    60, 50, 250, 180, 0xD945
        .long   0xE9000000, 0           # the full sync
        .org    0x101000
