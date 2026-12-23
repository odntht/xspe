;;;; spucode.lisp - the SPU program of spus.c, assembled by the ISA's own assembler and printed as C (spus.cmake)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One SPU of a group. Its arguments, each the low word of 64 bits: r3 the next one's space (SYS_SPU_THREAD_BASE and
;;;; its number, 0 for none), r4 a bit of its own, r5 1 in a ring. It starts as a C program does, with some hundred
;;;; instructions before its first store of its own: that store clears the place where the one before it leaves a value.
;;;;   chain   it waits for its signal, adds its bit to what it finds there and hands that on, with a signal
;;;;   ring    it hands its bit on at once, then waits, and adds its own bit to what it finds
;;;; The sum is its exit status.
(in-package :isa.spu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (flet ((put (cmd lsa off size)
           "CMD of SIZE bytes from LSA to the next one's space at the register OFF"
           `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (a 12 3 ,off) (wrch 18 12) (il 13 ,size) (wrch 19 13) (wrch 20 14)
             (il 14 ,cmd) (wrch 21 14))))
    (let ((hand-on `((ila 9 #x1000) (stqd 6 0 9) ,@(put #x20 9 10 16)
                     (ila 17 #x100C) (ilhu 18 5) (iohl 18 #x400C) ,@(put #xA0 17 18 4)))) ; its signal register 1
      (defparameter *spus-code*
        (spu-assemble
         `((rotqbyi 3 3 4) (rotqbyi 4 4 4) (rotqbyi 5 5 4)
           (il 2 60)
           start-up
           (ai 2 2 -1) (brnz 2 start-up)
           (ila 10 #x1010) (il 2 0) (stqd 2 0 10)
           (brnz 5 ring)
           (rdch 7 3) (lqd 6 0 10) (a 6 6 4)
           (brz 3 end)
           ,@hand-on
           (br end)
           ring
           (ori 6 4 0)
           ,@hand-on
           (rdch 7 3) (lqd 6 0 10) (a 6 6 4)
           end
           (wrch 28 6) (stop #x102)                  ; sys_spu_thread_exit
           (:align 16)))))))                         ; LV2 copies a segment by 16 bytes

(format t "/* made by tests/lv2/spucode.lisp */~%static const uint32_t spu_code[] __attribute__((aligned(16), section(\".rodata.spu\"))) = {~%")
(dolist (w (coerce *spus-code* 'list)) (format t "0x~8,'0Xu,~%" w))
(format t "};~%")
