;;;; dol_start.lisp - how a DOL starts: at a virtual entry with address translation on, at a physical one with it off.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; [DOLPHIN] IOS/IOS.cpp: a title of the console's own memory starts at a physical address with translation off, and its
;;;; code there sets up the CPU itself.

(in-package :sys.gc)

;; the program: the MSR it starts with to 2000h, then, where translation was off, on with it (rfi to the virtual address)
(defparameter *start-program*
  (ppu-assemble '((mfmsr 3)
                  (andi. 4 3 #x30)
                  (lis 5 0)
                  (bne on)
                  (stw 3 #x2000 5)
                  (lis 6 #x8000) (ori 6 6 #x342C)
                  (mtspr 26 6)
                  (li 7 #x32) (mtspr 27 7)
                  (rfi)
                  on
                  (lis 5 #x8000)
                  (lwz 8 #x2000 5) (addi 8 8 1) (stw 8 #x2004 5)
                  (stw 3 #x2008 5)
                  spin (b spin))
                #x80003400))

(defun start (entry)
  "the program as a DOL with ENTRY, 40 instructions run -> pc, and the three words it left"
  (gc-reset)
  (let ((d (stage-alloc #x400)))
    (dotimes (i 256) (mem-write 32 (+ d (* 4 i)) 0))
    (mem-write 32 d #x100) (mem-write 32 (+ d #x48) #x80003400) (mem-write 32 (+ d #x90) (* 4 (length *start-program*)))
    (mem-write 32 (+ d #xE0) entry)
    (loop for w in *start-program* for i from 0 do (mem-write 32 (+ d #x100 (* 4 i)) w))
    (setq *dol-ea* d)
    (dol-parse #x400))
  (dotimes (i 4) (gc-write32 (+ #x2000 (* 4 i)) 0))
  (dol-boot)
  (let ((msr (ppu-msr *cpu*)))
    (dotimes (i 40) (when (= *gc-stop* 0) (gc-step-one *cpu* 1)))
    (format t "entry ~8,'0X: starts with MSR ~8,'0X, stop ~D, pc ~8,'0X, left ~8,'0X ~8,'0X ~8,'0X~%" entry msr *gc-stop*
            (wrap 32 (ppu-pc *cpu*)) (gc-read32 #x2000) (gc-read32 #x2004) (gc-read32 #x2008))))

(start #x80003400)
(start #x00003400)
