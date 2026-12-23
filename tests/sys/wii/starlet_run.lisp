;;;; starlet_run.lisp - IMAGE as a program for Starlet: known by its form, loaded, and run beside Broadway.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; The form: [MINI] elfloader/stub.c (four words, a loader, an ELF file). The program here is the loader alone.

(in-package :sys.wii.lle)

(defun words->bytes (words) (loop for w in words append (loop for s from 24 downto 0 by 8 collect (ldb (byte 8 s) w))))
(defun image (elf-ident)
  "header, a loader of 14 words, and 64 bytes that begin as an ELF file"
  (append (words->bytes '(#x10 #x38 #x40 0))
          (words->bytes '(#xE59F0028      ; ldr r0, =0D800000h
                          #xE3A01000      ; mov r1, #0
                          #xE3A02A02      ; mov r2, #2000h
                          #xE2811001      ; again: add r1, r1, #1
                          #xE5821000      ; str r1, [r2]          the turns
                          #xE5903010      ; ldr r3, [r0, #10h]    HW_TIMER
                          #xE5823004      ; str r3, [r2, #4]
                          #xE5923008      ; ldr r3, [r2, #8]      what Broadway counts
                          #xE582300C      ; str r3, [r2, #12]
                          #xEAFFFFF8      ; b again
                          #xE1A00000 #xE1A00000 #x0D800000 0))
          elf-ident (loop repeat (- 64 (length elf-ident)) collect 0)))
(defun give (name bytes)
  (ref-host-file-put name (coerce bytes '(vector (unsigned-byte 8))))
  (setq *ref-host-args* (list name)))
(defun turns (n)
  "N slices of both CPUs"
  (dotimes (i n) (both-slice sys.gc::*cpu*)))
(defun left (what)
  (format t "~A: turns ~D, timer ~D, Broadway's count ~D as Starlet saw it ~D, cycles ~D, Starlet's instructions ~D~%" what
          (gc-read32 #x2000) (gc-read32 #x2004) (gc-read32 #x2008) (gc-read32 #x200C) sys.gc::*now* *starlet-insns*))

(gc-reset)
(give "ours.bin" (image '(#x7F #x45 #x4C #x46 1 2 1)))
(format t "load ~D, Starlet's ~D~%" (dol-load 0) *starlet-program*)
(sys.gc::image-boot)
(format t "starts at ~8,'0X, resets ~8,'0X, boot0 ~8,'0X, SRAM ~2,'0X, Broadway in reset ~A~%" (arm-pc *starlet*)
        sys.gc::*hw-resets* sys.gc::*hw-boot0* (logand sys.gc::*hw-srnprot* #x20) (sys.gc::hw-ppc-in-reset-p))
(turns 40)
(left "alone")

;; Broadway let go: it counts at 2008h
(loop for w in '(#x3C600000              ; lis r3, 0
                 #x60632000              ; ori r3, r3, 2000h
                 #x80830008              ; lwz r4, 8(r3)         again
                 #x38840001              ; addi r4, r4, 1
                 #x90830008              ; stw r4, 8(r3)
                 #x4BFFFFF4)             ; b again
      for a from #x3000 by 4 do (gc-write32 a w))
(sys.gc::hw-write32 #x194 #xFFFFFFCF)   ; both of its resets
(sys.gc::broadway-first-words #x3000)
(sys.gc::hw-write32 #x194 #xFFFFFFFF)
(turns 40)
(left "both")
;; A turn of Broadway that ends far past the slice, as a recompiled block does: Starlet gets the time that has passed, a third
;; of the cycles, and what is left over counts for the next turn
(let ((now sys.gc::*now*) (insns *starlet-insns*))
  (setq sys.gc::*cpi* 5000)
  (turns 1)
  (format t "a long turn: ~D cycles, Starlet ~D, left ~D;" (- sys.gc::*now* now) (- *starlet-insns* insns) *starlet-owed*)
  (turns 1)
  (format t " two: ~D, ~D, ~D~%" (- sys.gc::*now* now) (- *starlet-insns* insns) *starlet-owed*)
  (setq sys.gc::*cpi* 1))
(sys.gc::gc-say-other)

;; A program's own log, the semihosting call 4 (Arm state: SVC 123456h), shown with --log 2
(loop for w in '(#xE3A00004 #xE59F1004 #xEF123456 #xEAFFFFFE #x00000000 #x00002100) for a from #x1000 by 4 do (gc-write32 a w))
(gc-write32 #x1010 #x00002100)
(loop for c across (format nil "a line of its log~%") for a from #x2100 do (sys.gc::gc-write8 a (char-code c)) finally (sys.gc::gc-write8 a 0))
(setf (arm-pc *starlet*) #x1000)
(setq *fmt-verbose* 2)
(starlet-run 3)
(setq *fmt-verbose* 1)
(format t "after it: pc ~8,'0X, stop ~D~%" (arm-pc *starlet*) sys.gc::*gc-stop*)

;; What is not such a program: another byte order, a loader that runs past the file, too large a file
(give "little.bin" (image '(#x7F #x45 #x4C #x46 1 1 1)))
(format t "little-endian: ~D~%" (if (= (dol-load 0) 0) 0 1))
(give "cut.bin" (subseq (image '(#x7F #x45 #x4C #x46 1 2 1)) 0 100))
(format t "cut short: Starlet's ~D~%" (progn (dol-load 0) *starlet-program*))
