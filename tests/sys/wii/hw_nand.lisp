;;;; hw_nand.lisp - Wii LLE Slice 27 tests: Hollywood NAND flash controller MMIO and IRQ.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Status: UNVERIFIED against live Wii titles.

(in-package :sys.gc)

(defun w32 (pa v) (gc-write32 pa v))
(defun r32 (pa) (gc-read32 pa))
(defun w8 (pa v) (gc-write8 pa v))
(defun r8 (pa) (gc-read8 pa))

(gc-reset)
(dol-boot)

;; 1. Reset state and R/W storage across 0D010000h and mirror 0D810000h
(let ((r0 (r32 #x0D010000))
      (r1 (r32 #x0D010004))
      (r2 (r32 #x0D010008))
      (r3 (r32 #x0D01000C))
      (r4 (r32 #x0D010010))
      (r5 (r32 #x0D010014)))
  (w32 #x0D010004 #x01020304)
  (w32 #x0D010008 #x11223344)
  (w32 #x0D81000C #x55667788)
  (w32 #x0D010010 #x00004000)
  (w32 #x0D810014 #x00005000)
  (format t "nand-rw: rst ~X/~X/~X/~X/~X/~X rw ~8,'0X/~8,'0X/~8,'0X/~8,'0X/~8,'0X~%"
          r0 r1 r2 r3 r4 r5
          (r32 #x0D810004) (r32 #x0D810008) (r32 #x0D01000C)
          (r32 #x0D810010) (r32 #x0D010014)))

;; 2. NAND_CTRL EXEC=0 + IRQ=1 -> no IRQ
(w32 #x0C003000 #xFFFFFFFF)
(w32 #x0D000030 #xFFFFFFFF)
(w32 #x0D000038 #xFFFFFFFF)
(w32 #x0D000034 +hw-irq-nand+)
(w32 #x0D010000 #x40000000)
(let ((c0 (r32 #x0D010000))
      (pf0 (r32 #x0D000030))
      (af0 (r32 #x0D000038))
      (pi0 (r32 #x0C003000)))
  (format t "nand-noexec: ctrl ~8,'0X ppc ~X arm ~X pi ~X~%" c0 pf0 af0 pi0))

;; 3. NAND_CTRL EXEC=1 + IRQ=0 -> EXEC clears, no IRQ
(w32 #x0D010000 #x80000000)
(let ((c1 (r32 #x0D010000))
      (pf1 (r32 #x0D000030))
      (af1 (r32 #x0D000038))
      (pi1 (r32 #x0C003000)))
  (format t "nand-noirq: ctrl ~8,'0X ppc ~X arm ~X pi ~X~%" c1 pf1 af1 pi1))

;; 4. NAND_CTRL EXEC=1 + IRQ=1 -> raises +hw-irq-nand+ (2) in PPC/ARM flags and PI_INTCSR (14000)
(w32 #x0D010000 #xC0000000)
(let ((c2 (r32 #x0D010000))
      (pf2 (r32 #x0D000030))
      (af2 (r32 #x0D000038))
      (pi2 (r32 #x0C003000)))
  (w32 #x0D000030 +hw-irq-nand+)
  (w32 #x0D000038 +hw-irq-nand+)
  (w32 #x0C003000 #xFFFFFFFF)
  (format t "nand-irq: ctrl ~8,'0X ppc ~X arm ~X pi ~X post ~X/~X/~X~%"
          c2 pf2 af2 pi2 (r32 #x0D000030) (r32 #x0D000038) (r32 #x0C003000)))

;; 5. The chip's identity as an open firmware asks for it ([MINI] nand.c nand_get_id: one address byte, bit 13 data from the
;; chip, 40h bytes, an interrupt at the end), then the status cleared as it does it (irq.c: 7FFFFFFFh)
(let ((buf #x00004000))
  (dotimes (i 4) (w8 (+ buf i) 0))
  (w32 #x0D010010 buf)
  (w8 (+ buf #x40) #x5A)
  (w32 #x0D010000 #xC1902040)
  (let ((c3 (r32 #x0D010000))
        (b0 (r8 buf))
        (b1 (r8 (+ buf 1)))
        (b2 (r8 (+ buf 2)))
        (b3 (r8 (+ buf 3)))
        (pf3 (r32 #x0D000030))
        (pi3 (r32 #x0C003000)))
    (w32 #x0D000030 +hw-irq-nand+)
    (w32 #x0D000038 +hw-irq-nand+)
    (w32 #x0C003000 #xFFFFFFFF)
    (format t "nand-id: ctrl ~8,'0X id ~2,'0X~2,'0X~2,'0X~2,'0X irq ~X/~X post ~X past ~2,'0X~%"
            c3 b0 b1 b2 b3 pf3 pi3 (r32 #x0D000030) (r8 (+ buf #x40))))
  (w32 #x0D010000 #x7FFFFFFF)
  (let ((quiet (r32 #x0D010000)))
    (w32 #x0D010000 0)
    (format t "nand-quiet: ctrl ~8,'0X ~8,'0X~%" quiet (r32 #x0D010000))))

(format t "hw-nand-done: unknown ~D unmapped ~D~%" *io-unknown-count* *gc-unmapped*)
