// SPDX-License-Identifier: GPL-3.0-or-later
// Hooks judged by the program's own code (nnverifyr.lisp): a program that exports C library functions with real
// bodies, some of them wrong on purpose. The main thread calls each once and writes the results to `res`:
//   0x00 strlen(text)                       its own code is right
//   0x08 memcpy(buf, text, 16) - buf        right
//   0x10 memset(buf + 4, 'A', 5) - buf      its own code writes 'B' in the last byte
//   0x18 abs(-5)                            right
//   0x20 labs(-5)                           its own code stops at a brk: it does not come back
//   0x28 strcpy(buf + 16, word) - buf       right
//   0x30 strcmp(text, word)                 its own code answers -7
//   0x38 memset_s(buf + 40, 5 MiB, 'C', 4)  may write more than the judge keeps
//   0x40 strtol(word, 0, 1)                 a bad base: the hook hands the call to its own code, which answers 99
//   0x48 fabs(-1.5)                         right, a float's result
//   0x50 strcat(buf + 16, word) - buf       right; its own code calls strlen, hooked too
// Then svc #0x7 (ExitProcess).
        .section .text.crt0, "ax"
        .global _start
_start: b       start
        .word   __mod0 - _start         // MOD0's offset
        .space  0x78                    // room for the NRO header
start:  adrp    x20, res
        add     x20, x20, :lo12:res
        add     x21, x20, #0x80         // buf
        adr     x22, text
        adr     x23, word
        mov     x0, x22
        bl      strlen
        str     x0, [x20, #0x00]
        mov     x0, x21
        mov     x1, x22
        mov     x2, #16
        bl      memcpy
        sub     x0, x0, x21
        str     x0, [x20, #0x08]
        add     x0, x21, #4
        mov     w1, #0x41
        mov     x2, #5
        bl      memset
        sub     x0, x0, x21
        str     x0, [x20, #0x10]
        mov     w0, #-5
        bl      abs
        str     w0, [x20, #0x18]
        mov     x0, #-5
        bl      labs
        str     x0, [x20, #0x20]
        add     x0, x21, #16
        mov     x1, x23
        bl      strcpy
        sub     x0, x0, x21
        str     x0, [x20, #0x28]
        mov     x0, x22
        mov     x1, x23
        bl      strcmp
        str     w0, [x20, #0x30]
        add     x0, x21, #40
        mov     x1, #0x500000
        mov     w2, #0x43
        mov     x3, #4
        bl      memset_s
        str     w0, [x20, #0x38]
        mov     x0, x23
        mov     x1, #0
        mov     w2, #1
        bl      strtol
        str     x0, [x20, #0x40]
        fmov    d0, #-1.5
        bl      fabs
        str     d0, [x20, #0x48]
        add     x0, x21, #16
        mov     x1, x23
        bl      strcat
        sub     x0, x0, x21
        str     x0, [x20, #0x50]
        svc     #0x7
        b       .
text:   .asciz  "0123456789abcdef"
word:   .asciz  "zz-top"
        .p2align 2

        .text
        .macro  fn name
        .global \name
        .type   \name, %function
\name:
        .endm
        fn      strlen
        mov     x1, x0
1:      ldrb    w2, [x1], #1
        cbnz    w2, 1b
        sub     x0, x1, x0
        sub     x0, x0, #1
        ret
        fn      memcpy
        mov     x3, #0
1:      cmp     x3, x2
        b.eq    2f
        ldrb    w4, [x1, x3]
        strb    w4, [x0, x3]
        add     x3, x3, #1
        b       1b
2:      ret
        fn      memset
        mov     x3, #0
1:      sub     x4, x2, #1
        cmp     x3, x4
        b.eq    2f
        strb    w1, [x0, x3]
        add     x3, x3, #1
        b       1b
2:      mov     w4, #0x42
        strb    w4, [x0, x3]
        ret
        fn      abs
        cmp     w0, #0
        cneg    w0, w0, lt
        ret
        fn      labs
        brk     #1
        ret
        fn      strcpy
        mov     x3, #0
1:      ldrb    w4, [x1, x3]
        strb    w4, [x0, x3]
        add     x3, x3, #1
        cbnz    w4, 1b
        ret
        fn      strcmp
        mov     w0, #-7
        ret
        fn      memset_s
        mov     w0, #0x77
        ret
        fn      strtol
        mov     x0, #99
        ret
        fn      fabs
        fabs    d0, d0
        ret
        fn      strcat
        stp     x29, x30, [sp, #-32]!
        stp     x19, x20, [sp, #16]
        mov     x19, x0
        mov     x20, x1
        bl      strlen
        add     x3, x19, x0
1:      ldrb    w4, [x20], #1
        strb    w4, [x3], #1
        cbnz    w4, 1b
        mov     x0, x19
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

        .section .rodata
        .p2align 2
        .hidden __bss_start
        .hidden _end
__mod0: .ascii  "MOD0"
        .word   _DYNAMIC - __mod0
        .word   __bss_start - __mod0
        .word   _end - __mod0
        .word   0, 0, 0

        .data
        .p2align 4
res:    .space  0xC0                    // the results, then buf at 0x80
