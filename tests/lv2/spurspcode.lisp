;;;; spurspcode.lisp - what spursp.c is made with, printed as C: a program of the N64's RSP in an SPU's words, and what a
;;;; run of it begins and must end with (core.cmake)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The local store: 0000h the RSP's DMEM, 2000h its state as the PPU has it (src/rec/emitspu.lisp says which bytes), with
;;;; the program's constants behind it, 3000h the program that takes jobs (here), 4000h on the translated code. A job is a
;;;; word in a line of main memory that the SPU watches, its low two bits what to do: 1 both pages in, a run, both back; 2
;;;; the end; 3 both pages in and back with no run. The answer is the job's word and the decrementer's ticks: for the
;;;; run alone, and for all of the job.
;;;;
;;;; What a run must end with is the RSP's own executor's (tests/rec/rspmix.lisp).
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun spu-job-program (entry constants)
    "the words of the program that takes jobs, at 3000h, for a run that starts at ENTRY, finds CONSTANTS, a list of
     (register . 128 bits), in registers (they lie at 2C00h, in this order) and returns to the address in r0"
    (flet ((dma (cmd lsa ea size)
             `((isa.spu::wrch 16 ,lsa) (isa.spu::il 14 0) (isa.spu::wrch 17 14) (isa.spu::wrch 18 ,ea) (isa.spu::il 14 ,size)
               (isa.spu::wrch 19 14) (isa.spu::il 14 1) (isa.spu::wrch 20 14) (isa.spu::il 14 ,cmd) (isa.spu::wrch 21 14)))
           (done () '((isa.spu::il 14 2) (isa.spu::wrch 23 14) (isa.spu::rdch 14 24))))
      (isa.spu::spu-assemble
       ;; r3 the pages in, r4 the pages out, r5 the two lines, each the low word of 64 bits: kept at 2F00h over a run,
       ;; which may use every register
       `((isa.spu::rotqbyi 10 3 4) (isa.spu::rotqbyi 11 4 4) (isa.spu::rotqbyi 12 5 4)
         (isa.spu::ila 20 #x2F00) (isa.spu::stqd 10 0 20) (isa.spu::stqd 11 16 20) (isa.spu::stqd 12 32 20)
         (isa.spu::il 2 0) (isa.spu::stqd 2 48 20)                ; the last job
         (isa.spu::il 2 -1) (isa.spu::wrch 7 2) (isa.spu::il 2 2) (isa.spu::wrch 22 2)
         wait
         (isa.spu::ila 20 #x2F00) (isa.spu::lqd 12 32 20) (isa.spu::lqd 22 48 20) (isa.spu::ila 21 #x2E00)
         look
         ,@(dma #xD0 21 12 128) (isa.spu::rdch 14 27)
         (isa.spu::lqd 23 0 21) (isa.spu::ceq 7 23 22) (isa.spu::brnz 7 look)
         (isa.spu::stqd 23 48 20) (isa.spu::andi 24 23 3) (isa.spu::ceqi 7 24 2) (isa.spu::brnz 7 end)
         (isa.spu::rdch 25 8) (isa.spu::stqd 25 64 20)
         (isa.spu::lqd 10 0 20) (isa.spu::il 13 0) (isa.spu::ai 15 10 0) (isa.spu::ila 16 #x2000)
         ,@(dma #x40 13 15 4096)
         (isa.spu::ila 17 4096) (isa.spu::a 15 15 17)
         ,@(dma #x40 16 15 #xC80) ,@(done)                       ; the state and the constants, not what is behind them
         (isa.spu::il 26 0) (isa.spu::ceqi 7 24 3) (isa.spu::brnz 7 back)
         (isa.spu::rdch 27 8) (isa.spu::stqd 27 80 20)
         (isa.spu::ila 1 #x2C00)
         ,@(loop for (r) in constants for k from 0
                 do (assert (> r 1)) collect `(isa.spu::lqd ,r ,(* 16 k) 1))
         (isa.spu::brasl 0 ,entry)
         (isa.spu::rdch 28 8) (isa.spu::ila 20 #x2F00) (isa.spu::lqd 27 80 20) (isa.spu::sf 26 28 27)
         back
         (isa.spu::ila 20 #x2F00) (isa.spu::lqd 11 16 20) (isa.spu::il 13 0) (isa.spu::ila 16 #x2000)
         ,@(dma #x20 13 11 4096)
         (isa.spu::ila 17 4096) (isa.spu::a 15 11 17)
         ,@(dma #x20 16 15 #xC80) ,@(done)
         (isa.spu::rdch 28 8) (isa.spu::lqd 25 64 20) (isa.spu::sf 29 28 25)
         ;; the answer: the job, the run's ticks, the job's
         (isa.spu::lqd 23 48 20) (isa.spu::fsmbi 30 #xF000) (isa.spu::and 30 30 23)
         (isa.spu::fsmbi 31 #x0F00) (isa.spu::rotqbyi 26 26 12) (isa.spu::and 31 31 26) (isa.spu::or 30 30 31)
         (isa.spu::fsmbi 31 #x00F0) (isa.spu::rotqbyi 29 29 8) (isa.spu::and 31 31 29) (isa.spu::or 30 30 31)
         (isa.spu::stqd 30 96 20) (isa.spu::ai 21 20 96) (isa.spu::lqd 12 32 20) (isa.spu::ai 15 12 128)
         ,@(dma #x22 21 15 16) ,@(done)
         (isa.spu::br wait)
         end
         (isa.spu::wrch 28 23) (isa.spu::stop #x102)
         (:align 16))))))

(defun print-words (name words)
  (format t "static const uint32_t ~A[] __attribute__((aligned(16), section(\".rodata.spu\"))) = {~%" name)
  (dolist (w words) (format t "0x~8,'0Xu,~%" w))
  (format t "};~%"))

(defun print-pages (name &rest pages)
  (format t "static const uint8_t ~A[~D] = {" name (* 4096 (length pages)))
  (dolist (p pages) (dotimes (i 4096) (when (= (mod i 32) 0) (terpri)) (format t "~D," (aref p i))))
  (format t "~%};~%"))

(defun print-rsp-job (words entry constants make)
  "the header of spursp.c: WORDS for 4000h, a run from ENTRY with CONSTANTS, and MAKE's start and what it must end with"
  (let* ((cpu (isa.mips::make-mips)) (dmem nil) (state nil))
    (funcall make cpu)
    (setq dmem (isa.mips::rsp-dmem-page) state (isa.mips::rsp-state-page cpu))
    (loop for (nil . v) in constants for at from #xC00 by 16
          do (dotimes (i 16) (setf (aref state (+ at i)) (ldb (byte 8 (* 8 (- 15 i))) v))))
    (format t "/* made by tests/lv2/spurspcode.lisp */~%")
    (print-words "spu_jobs" (coerce (spu-job-program entry constants) 'list))
    (print-words "spu_code" (append words (loop repeat (mod (- (length words)) 4) collect 0)))
    (print-pages "rsp_start" dmem state)
    (format t "#define RSP_INSNS ~Du~%" (isa.mips::rsp-mix-run cpu))
    (print-pages "rsp_want" (isa.mips::rsp-dmem-page) (isa.mips::rsp-state-page cpu))
    (format t "static const uint32_t rsp_seen[][2] = {{0, 4096}~{, {~{~D, ~D~}}~}};~%"
            (mapcar (lambda (p) (list (+ 4096 (car p)) (+ 4096 (cdr p)))) isa.mips::*rsp-state-seen*))))
