;;;; sputripcode.lisp - the SPU program of sputrip.c, assembled by the ISA's own assembler and printed as C (core.cmake)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An SPU that takes jobs. Its arguments, each the low word of 64 bits: r3 the job's 4 KiB of input in main memory, r4
;;;; those of its output, r5 two lines of 128 bytes, the PPU's and then its own, r6 how a job comes: 0 by the mailbox, 1
;;;; by signal register 1, 2 by the first word of the PPU's line, which it reads until it is another one.
;;;; A job is a word, its low two bits what to do: 0 nothing, 1 the input in, KERNEL over it, the output back, 2 the end,
;;;; 3 the input in and back as it is. The answer is the job's word and, beside it, the decrementer's ticks for the work,
;;;; in the SPU's line, behind the output (a fence).
;;;;
;;;; KERNEL (r3 from, r4 to, r5 quadwords, all in the local store, r0 where it goes back): 1 added to each of the
;;;; eight lanes of 16 bits.
(in-package :isa.spu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (flet ((dma (cmd lsa ea size)
           "CMD of SIZE bytes in tag group 1 between the local store at register LSA and main memory at register EA"
           `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (wrch 18 ,ea) (il 14 ,size) (wrch 19 14) (il 14 1) (wrch 20 14)
             (il 14 ,cmd) (wrch 21 14)))
         (done () "until tag group 1 has nothing left to do"
           '((il 14 2) (wrch 23 14) (rdch 14 24))))
    (defparameter *sputrip-code*
      (spu-assemble
       `((rotqbyi 100 3 4) (rotqbyi 101 4 4) (rotqbyi 102 5 4) (rotqbyi 103 6 4) (ai 104 102 128)
         (il 2 -1) (wrch 7 2)                                   ; the decrementer
         (il 2 2) (wrch 22 2)                                   ; tag group 1 is asked about
         (il 80 0) (ila 81 #x2000) (ila 82 #x2080) (ila 83 #x4000) (ila 84 #x5000)
         wait
         (ceqi 7 103 1) (brnz 7 by-signal) (ceqi 7 103 2) (brnz 7 by-line)
         (rdch 10 29) (br job)
         by-signal
         (rdch 10 3) (br job)
         by-line
         ,@(dma #xD0 81 102 128) (rdch 14 27)                   ; getllar
         (lqd 10 0 81) (ceq 7 10 80) (brnz 7 by-line)
         job
         (ori 80 10 0) (andi 107 10 3) (il 90 0)
         (brz 107 answer) (ceqi 7 107 2) (brnz 7 end)
         (rdch 91 8)
         ,@(dma #x40 83 100 4096) ,@(done)                      ; get
         (ori 85 83 0) (ceqi 7 107 3) (brnz 7 back)
         (ori 3 83 0) (ori 4 84 0) (il 5 256) (brsl 0 kernel) (ori 85 84 0)
         back
         ,@(dma #x20 85 101 4096) ,@(done)                      ; put
         (rdch 92 8) (sf 90 92 91)                              ; it counts down
         answer
         (fsmbi 93 #xF000) (and 93 93 80) (fsmbi 94 #x0F00) (rotqbyi 90 90 12) (and 94 94 90) (or 93 93 94) (stqd 93 0 82)
         ,@(dma #x22 82 104 16) ,@(done)                        ; putf
         (br wait)
         end
         (wrch 28 80) (stop #x102)                              ; sys_spu_thread_exit
         kernel
         (ilh 10 1)
         next
         (lqd 11 0 3) (ah 11 11 10) (stqd 11 0 4) (ai 3 3 16) (ai 4 4 16) (ai 5 5 -1) (brnz 5 next)
         (bi 0)
         (:align 16))))))                                       ; LV2 copies a segment by 16 bytes

;; a program that ends at once: it lies in the executable's first data, whose segment has no right for an SPU (lv2.ld)
(defparameter *barred-code* (spu-assemble '((il 3 1) (wrch 28 3) (stop #x102) (:align 16))))

(format t "/* made by tests/lv2/sputripcode.lisp */~%")
(dolist (x (list (list "spu_code" ".rodata.spu" *sputrip-code*) (list "barred_code" ".data.rel.ro.spu" *barred-code*)))
  (format t "static const uint32_t ~A[] __attribute__((aligned(16), section(\"~A\"))) = {~%" (first x) (second x))
  (dolist (w (coerce (third x) 'list)) (format t "0x~8,'0Xu,~%" w))
  (format t "};~%"))
