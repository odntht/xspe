;;;; spulink.lisp - what an N64 kit on a PS3 reads to run its RSP on an SPU (src/sys/n64/rspspu.lisp, --rsp-spu), as lines of
;;;; words: the code that takes the kit's jobs, and the program for a content of IMEM
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A job is four words in a line that the SPU watches: its number times 4 and its kind, then for kind 0, a program: its
;;;; address, its bytes, where a run starts in it. Kind 1 is a run: the state and DMEM in, the program, both back; 3 is 0 and then 1; 2 the end.
;;;; The answer goes to the line behind, once both have arrived: the job's word.
(in-package :rec)

(defun spu-link-words ()
  "the code at 3F000h: r3 DMEM's address, r4 the state's, r5 the line's"
  (flet ((dma (cmd lsa ea &optional size)
           `((isa.spu::wrch 16 ,lsa) (isa.spu::il 14 0) (isa.spu::wrch 17 14) (isa.spu::wrch 18 ,ea)
             ,@(if size `((isa.spu::il 14 ,size) (isa.spu::wrch 19 14)) '((isa.spu::wrch 19 17)))
             (isa.spu::il 14 1) (isa.spu::wrch 20 14) (isa.spu::il 14 ,cmd) (isa.spu::wrch 21 14)))
         (done () '((isa.spu::il 14 2) (isa.spu::wrch 23 14) (isa.spu::rdch 14 24))))
    (isa.spu::spu-assemble
     `((isa.spu::rotqbyi 10 3 4) (isa.spu::rotqbyi 11 4 4) (isa.spu::rotqbyi 12 5 4)
       (isa.spu::ila 20 #x3F800) (isa.spu::stqd 10 0 20) (isa.spu::stqd 11 16 20) (isa.spu::stqd 12 32 20)
       (isa.spu::il 2 0) (isa.spu::stqd 2 48 20)                ; the last job
       (isa.spu::il 2 -1) (isa.spu::wrch 7 2) (isa.spu::il 2 2) (isa.spu::wrch 22 2)
       wait
       (isa.spu::ila 20 #x3F800) (isa.spu::lqd 12 32 20) (isa.spu::lqd 22 48 20) (isa.spu::ila 21 #x3F900)
       look
       ,@(dma #xD0 21 12 128) (isa.spu::rdch 14 27)
       (isa.spu::lqd 23 0 21) (isa.spu::ceq 7 23 22) (isa.spu::brnz 7 look)
       (isa.spu::stqd 23 48 20) (isa.spu::andi 24 23 3) (isa.spu::ceqi 7 24 2) (isa.spu::brnz 7 end)
       (isa.spu::ceqi 7 24 1) (isa.spu::brnz 7 run)
       ;; a program: its pieces of 16 KiB to 3000h on
       (isa.spu::rotqbyi 10 23 4) (isa.spu::rotqbyi 11 23 8) (isa.spu::rotqbyi 9 23 12) (isa.spu::stqd 9 112 20)
       (isa.spu::ila 13 #x3000)
       piece
       (isa.spu::ila 16 #x4000) (isa.spu::clgt 7 11 16) (isa.spu::selb 17 11 16 7)
       ,@(dma #x40 13 10) ,@(done)
       (isa.spu::a 13 13 17) (isa.spu::a 10 10 17) (isa.spu::sf 11 17 11) (isa.spu::brnz 11 piece)
       (isa.spu::ceqi 7 24 3) (isa.spu::brnz 7 run)
       (isa.spu::br answer)
       run
       (isa.spu::lqd 10 0 20) (isa.spu::lqd 11 16 20) (isa.spu::il 13 0) (isa.spu::ila 16 #x2000)
       ,@(dma #x40 13 10 4096) ,@(dma #x40 16 11 4096) ,@(done)
       (isa.spu::lqd 9 112 20) (isa.spu::sync) (isa.spu::bisl 0 9)
       (isa.spu::ila 20 #x3F800) (isa.spu::lqd 10 0 20) (isa.spu::lqd 11 16 20) (isa.spu::il 13 0) (isa.spu::ila 16 #x2000)
       ,@(dma #x20 13 10 4096) ,@(dma #x20 16 11 4096) ,@(done)
       answer
       (isa.spu::ila 20 #x3F800) (isa.spu::ila 21 #x3F800) (isa.spu::ai 21 21 48) (isa.spu::lqd 12 32 20) (isa.spu::ai 15 12 128)
       ,@(dma #x22 21 15 16) ,@(done)
       (isa.spu::br wait)
       end
       (isa.spu::ila 20 #x3F800) (isa.spu::ila 21 #x3F800) (isa.spu::ai 21 21 48) (isa.spu::lqd 12 32 20) (isa.spu::ai 15 12 128)
       ,@(dma #x22 21 15 16) ,@(done)
       (isa.spu::wrch 28 23) (isa.spu::stop #x102)
       (:align 16)))))

(defparameter *link-cells*
  '((isa.mips::rsp-cop0-read  #x2F00 (0 1 2 3 4 5 6 8 9 10 11 12 13 14 15))
    (isa.mips::rsp-cop0-write #x2F00 (0 1)))
  "COP0 as the kit has it: every register but the semaphore is read from its word; only the two addresses of a DMA are written")

(defun print-link-words (name words)
  (format t "file ~A~%" name)
  (loop for w in words for i from 1 do (format t "~8,'0X~:[ ~;~%~]" w (= (mod i 8) 0)))
  (format t "~%"))

(defun print-link-program (name imem entries)
  "NAME.spu for the content IMEM: RSPU, the program's bytes, its start, 0, the program from 3000h on"
  (multiple-value-bind (code entry) (spu-guest-program 'isa.mips::rsp imem entries :cells *link-cells*)
    (let* ((words (coerce code 'list)) (pad (mod (- (length words)) 4)))
      (print-link-words (format nil "~A.spu" name)
                        (append (list #x52535055 (* 4 (+ (length words) pad)) entry 0) words (loop repeat pad collect 0))))))
