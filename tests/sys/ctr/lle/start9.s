@ start9.s - the ARM9's half of a program that checks how a FIRM starts (tests.cmake, ctr_lle_start): what it is handed, the
@ vectors and functions of the boot ROM's open half, and its own exception stacks. Each answer goes to 1FF90000h on.
@ SPDX-License-Identifier: GPL-3.0-or-later
.syntax unified
.arm
.global _start
_start:
  b go
  .org 0x08                 @ 08000000h is the boot ROM's IRQ vector's target: at the start it is this program's entry too
  .org 0x18                 @ the undefined instruction's
  b undef
  .org 0x40
go:
  ldr r10, =0x1FF90000
  str r0, [r10, #0x00]      @ argc
  ldr r3, [r1]              @ argv[0]
  ldr r3, [r3]
  str r3, [r10, #0x04]      @ its first four letters
  str r2, [r10, #0x08]
  mrs r3, cpsr
  str r3, [r10, #0x0C]
  mrc p15, 0, r3, c1, c0, 0
  str r3, [r10, #0x10]
  @ the undefined instruction's vector, at FFFF0004h, leads to 08000018h
  msr cpsr_c, #0xDB
  ldr sp, =0x080F0000
  msr cpsr_c, #0xD3
  ldr sp, =0x080E0000
  .word 0xE7F000F0          @ udf #0
  str r4, [r10, #0x14]
  @ boot9's enterCriticalSection and leaveCriticalSection: from I 0, the old bit, then I back to 0
  msr cpsr_c, #0x5F
  ldr sp, =0x080D0000
  ldr r3, =0xFFFF06EC
  blx r3
  str r0, [r10, #0x18]
  mrs r1, cpsr
  str r1, [r10, #0x1C]
  ldr r3, =0xFFFF0700
  blx r3
  mrs r1, cpsr
  str r1, [r10, #0x20]
  @ enableDCache gives the old bit; the register has it
  ldr r3, =0xFFFF0798
  blx r3
  str r0, [r10, #0x24]
  mrc p15, 0, r1, c1, c0, 0
  str r1, [r10, #0x28]
  @ memcpy32: 8 bytes
  adr r0, words
  add r1, r10, #0x2C
  mov r2, #8
  ldr r3, =0xFFFF0374
  blx r3
  @ an IRQ: the vector at FFFF0018h leads to 08000000h, where a branch to the handler is put now
  ldr r0, =0x08000000
  adr r1, irq
  sub r1, r1, r0
  sub r1, r1, #8
  mov r1, r1, lsr #2
  orr r1, r1, #0xEA000000
  str r1, [r0]
  msr cpsr_c, #0xD2
  ldr sp, =0x080C0000
  msr cpsr_c, #0xDF
  ldr r0, =0x10001000       @ IE: timer 0
  mov r1, #0x100
  str r1, [r0]
  ldr r0, =0x10003000       @ timer 0: from FFF0h, on, with its interrupt
  ldr r1, =0x00C0FFF0
  str r1, [r0]
  msr cpsr_c, #0x5F
1: ldr r0, [r10, #0x34]
  cmp r0, #0
  beq 1b
  msr cpsr_c, #0xDF
  @ last: a function that the stand-in has not (cpuSet): the run stops there and says so
  ldr r0, =0x600D0009
  str r0, [r10, #0x38]
2: ldr r0, [r10, #0x4C]     @ the ARM11's cores first
  cmp r0, #0
  beq 2b
  ldr r3, =0xFFFF03A4
  blx r3
  b .
undef:
  mov r4, lr
  movs pc, lr
irq:
  push {r0, r1}
  ldr r0, =0x10001004       @ IF
  ldr r1, [r0]
  str r1, [r10, #0x34]
  str r1, [r0]
  ldr r0, =0x10003000
  mov r1, #0
  str r1, [r0]
  pop {r0, r1}
  subs pc, lr, #4
words: .word 0x03020100, 0x07060504
.pool
