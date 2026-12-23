;; Two AArch32 models with a CP15 each in one build: arm11 first, arm946e second, as the 3DS's lle has them. MRC and
;; MCR reach the registers of the CPU's own model, and an exception's entry is its own (CPSR.A is ARMv6's). The words
;; are llvm-mc's (LLVM 23.1.6, --triple=armv6k); the values are cp15.lisp's tables and mode.lisp's.
(in-package :isa.a32)

(defvar *fails* 0)
(defconstant +p+ #x1000)

(defun want (what got expected)
  (format t "~52A ~8,'0X~:[  WRONG, want ~8,'0X~;~]~%" what got (= got expected) expected)
  (unless (= got expected) (incf *fails*)))

(defvar *eleven* (make-arm))
(defvar *nine* (make-arm))

;; WORD at +P+ in A32 with CPSR on CPU, one step of its model (NINE: the arm946e)
(defun run-on (cpu nine word &optional (cpsr #xD3))
  (setf (arm-cpsr cpu) cpsr (arm-exc cpu) 0 (arm-pc cpu) +p+)
  (mem-write 32 +p+ word :le)
  (if nine (arm-step-of arm946e cpu) (arm-step cpu)))
(defun r0 (cpu) (aref (arm-r cpu) 0))

(format t "models ~(~{~A~^ ~}~)~%" (a32-models))

;; mrc p15, 0, r0, c0, c0, 0: each CPU's main ID
(run-on *eleven* nil #xEE100F10)
(want "arm11 mrc c0, c0, 0: its main ID" (r0 *eleven*) #x410FB025)
(run-on *nine* t #xEE100F10)
(want "arm946e mrc c0, c0, 0: its main ID" (r0 *nine*) #x41059461)

;; mcr, mrc p15, 0, r0, c9, c1, 0: the DTCM's region, which the arm11 has not
(setf (aref (arm-r *nine*) 0) #xFFF0000B (aref (arm-r *eleven*) 0) #xFFF0000B)
(run-on *nine* t #xEE090F11)
(want "arm946e mcr c9, c1, 0: no exception" (arm-exc *nine*) 0)
(run-on *nine* t #xEE190F11)
(want "arm946e mrc c9, c1, 0: the region, its mask" (r0 *nine*) #xFFF0000A)
(run-on *eleven* nil #xEE090F11)
(want "arm11 mcr c9, c1, 0: undefined" (arm-exc *eleven*) +exc-illegal+)

;; mcr p15, 0, r0, c1, c0, 0: the TCMs' bits are the arm946e's, whose mask has no bit 22
(setf (aref (arm-r *nine*) 0) #x00452078 (aref (arm-r *eleven*) 0) #x00452078)
(run-on *nine* t #xEE010F10)
(want "arm946e mcr c1, c0, 0: control" (aref (arm-cp15 *nine*) +cp15-control+) #x00052078)
(want "  V: the high vectors" (arm-vbase *nine*) #xFFFF0000)
(run-on *eleven* nil #xEE010F10)
(want "arm11 mcr c1, c0, 0: control" (aref (arm-cp15 *eleven*) +cp15-control+) #x00452078)

;; mrc p15, 0, r0, c0, c0, 5: the MPCore's CPU ID, which the arm946e has not
(setf (aref (arm-cp15 *eleven*) +cp15-mpidr+) 1)
(run-on *eleven* nil #xEE100FB0)
(want "arm11 mrc c0, c0, 5: the CPU ID" (r0 *eleven*) 1)
(run-on *nine* t #xEE100FB0)
(want "arm946e mrc c0, c0, 5: undefined" (arm-exc *nine*) +exc-illegal+)

;; an exception's entry: the undefined instruction's leaves A, a prefetch abort's (bkpt) sets it on ARMv6 alone
(want "arm946e, taken" (arm-take-exception-of arm946e *nine*) 1)
(want "  CPSR" (arm-cpsr *nine*) #xDB)
(run-on *nine* t #xE1200070)
(want "arm946e bkpt, taken" (arm-take-exception-of arm946e *nine*) 1)
(want "  CPSR: no A" (arm-cpsr *nine*) #xD7)
(run-on *eleven* nil #xE1200070)
(want "arm11 bkpt, taken" (arm-take-exception *eleven*) 1)
(want "  CPSR: A" (arm-cpsr *eleven*) #x1D7)

;; an interrupt, taken by the step (the word is not run)
(setf (arm-irq-line *nine*) 1 (arm-irq-line *eleven*) 1)
(run-on *nine* t #xE1A00000 #x1F)
(want "arm946e IRQ: CPSR, no A" (arm-cpsr *nine*) #x92)
(want "  pc" (arm-pc *nine*) #xFFFF0018)
(run-on *eleven* nil #xE1A00000 #x1F)
(want "arm11 IRQ: CPSR, A" (arm-cpsr *eleven*) #x192)

;; the reset
(arm-reset-of arm946e *nine*)
(want "arm946e reset: CPSR, no A" (arm-cpsr *nine*) #xD3)
(arm-reset *eleven*)
(want "arm11 reset: CPSR, A" (arm-cpsr *eleven*) #x1D3)

(format t "~A wrong~%" *fails*)
