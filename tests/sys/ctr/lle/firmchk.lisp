;;;; firmchk.lisp - what a FIRM file is refused for, by name, and where each of its sections goes (boot.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ctr.lle)

(defconstant +f+ #x26000000)
(defconstant +n+ #x500)

(defun word (off v) (declare (type u32 off v)) (mem-write 32 (+ +f+ off) v :le))

(defun section (k off addr size method)
  "section K of the FIRM at +F+, its SHA-256 made"
  (declare (type u32 k off addr size method))
  (let ((h (+ #x40 (* k #x30))))
    (declare (type u32 h))
    (word h off) (word (+ h 4) addr) (word (+ h 8) size) (word (+ h 12) method)
    (sha256-message (+ +f+ off) size (+ +f+ h 16)))
  nil)

(defun make-firm ()
  "the ARM9's memory by the NDMA, the AXI memory by the XDMA, the FCRAM by the CPU, as fastboot3DS, GodMode9 and others ask"
  (lle-zero-range +f+ +n+)
  (word 0 #x4D524946) (word 8 #x1FF80000) (word 12 #x08000000)
  (dotimes (i #xC0) (word (+ #x200 (* i 4)) (+ #xA0000000 i)))
  (section 0 #x200 #x08000000 #x100 0)
  (section 1 #x300 #x1FF80000 #x100 1)
  (section 2 #x400 #x20001000 #x100 2)
  nil)

(defun try (what)
  (say-on 0 "-- ") (host-write-string what) (host-newline)
  (say 0 "   accepted " (udec (lle-check-firm +f+ +n+)))
  nil)

(defun main ()
  (lle-reset)
  (make-firm) (try "as it is")
  (lle-load-firm-mem +f+ +n+)
  (say 0 "   the ARM9's word " (hex (lle-read32 1 #x08000004) 8) ", the AXI's " (hex (lle-read32 0 #x1FF80004) 8)
       ", the FCRAM's " (hex (lle-read32 0 #x20001004) 8) ", unanswered " (udec *lle-unmapped*))
  (say 0 "   entries " (hex (arm-pc *arm9*) 8) " " (hex (arm-pc *arm11-0*) 8) ", core 1 at " (hex (arm-pc *arm11-1*) 8))
  (make-firm) (word 0 0) (try "no magic word")
  (make-firm) (word 12 0) (try "no ARM9 entry")
  (make-firm) (word #x300 0) (try "a word of section 1 changed")
  (make-firm) (word #x40 #x100) (try "section 0 in the header")
  (make-firm) (word #xA8 #x104) (try "section 2 longer than the file")
  (make-firm) (word #xA0 #xFFFFFF00) (try "section 2 far outside")
  nil)
(main)
