@ start11.s - the ARM11's half (start9.s): core 1 waits in the boot ROM until it is called.
@ SPDX-License-Identifier: GPL-3.0-or-later
.syntax unified
.arm
.global _start
_start:
  ldr r10, =0x1FF90040
  mrs r3, cpsr
  str r3, [r10, #0x00]
  ldr r0, =0x1FFFFFDC       @ core 1's entry, then the software interrupt 1 to it
  adr r1, core1
  str r1, [r0]
  ldr r0, =0x17E01F00
  ldr r1, =0x00020001
  str r1, [r0]
  b .
core1:
  ldr r10, =0x1FF90040
  mrc p15, 0, r0, c0, c0, 5
  str r0, [r10, #0x04]
  mrs r3, cpsr
  str r3, [r10, #0x08]
  ldr r0, =0x600D0011
  str r0, [r10, #0x0C]
  b .
.pool
