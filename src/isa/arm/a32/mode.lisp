;;;; mode.lisp - AArch32's privileged state: the processor modes, the banked registers, the SPSRs, exception entry and return, the IRQ and FIQ lines.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A model with :privileged (arm7tdmi, arm946e, arm11) runs every mode of
;;;; [ARMARM5] A2.2: User (#x10), FIQ (#x11), IRQ (#x12), Supervisor (#x13),
;;;; Abort (#x17), Undefined (#x1B) and System (#x1F), CPSR.M. A model
;;;; without it (a9, a57) runs User mode alone, as before: none of this file
;;;; is defined there, and the state has none of its slots (state.lisp), so
;;;; those builds generate the same code.
;;;;
;;;; The banked registers ([ARMARM5] A2.3): R13 and R14 of each exception
;;;; mode, and R8-R12 of FIQ mode, are registers of their own. The file R
;;;; (state.lisp) holds the current mode's view; the copies of the other
;;;; modes are in BANK, and a change of CPSR.M (ARM-SWITCH-MODE) exchanges
;;;; them. So an instruction reads and writes R as at User mode, at no cost,
;;;; and only a mode change pays. BANK's layout, by the bank index
;;;; ARM-BANK-OF gives (0 User and System, 1 FIQ, 2 IRQ, 3 Supervisor,
;;;; 4 Abort, 5 Undefined; as [SCARLETNX]'s src/nds/cpu/cpu.c):
;;;;
;;;;   0-5    R13 of bank 0-5          12-16  R8-R12 of every mode but FIQ
;;;;   6-11   R14 of bank 0-5          17-21  R8-R12 of FIQ mode
;;;;
;;;; SPSR is indexed by the bank (1-5; 0 is not used: User and System
;;;; modes have none, and reading it there is UNPREDICTABLE).
;;;;
;;;; The exceptions ([ARMARM5] A2.6): an instruction still raises its kind
;;;; (:illegal, :syscall, :breakpoint, :alignment), and the step stops, as
;;;; at User mode. The machine then chooses: ARM-TAKE-EXCEPTION enters the
;;;; exception at its vector (the architecture's behaviour), or the machine
;;;; runs it itself (an HLE BIOS's SWI). ARM-ENTER-EXCEPTION enters any
;;;; vector, for a reset or an abort a device gives. In a build with several
;;;; models each has its own (ARM-TAKE-EXCEPTION-OF, exec.lisp), since A is
;;;; ARMv6's. The entry:
;;;;
;;;;   R14_<mode> := the return link    SPSR_<mode> := CPSR
;;;;   CPSR.M := the vector's mode      CPSR.T := 0, I := 1
;;;;   F := 1 for reset and FIQ         A := 1 (ARMv6) for reset, the aborts, IRQ, FIQ
;;;;   PC := VBASE + the vector's offset
;;;;
;;;;   vector                      offset  mode  return link
;;;;   reset                       #x00    svc   (UNKNOWN: 0)
;;;;   undefined instruction       #x04    und   the next instruction
;;;;   SWI (SVC)                   #x08    svc   the next instruction
;;;;   prefetch abort (BKPT too)   #x0C    abt   the instruction + 4
;;;;   data abort                  #x10    abt   the instruction + 8
;;;;   IRQ                         #x18    irq   the next instruction + 4
;;;;   FIQ                         #x1C    fiq   the next instruction + 4
;;;;
;;;; VBASE is #x00000000 or #xFFFF0000 (the high vectors), CP15's control
;;;; register's V bit on the arm946e and arm11 (cp15.lisp), the machine's
;;;; choice on the arm7tdmi (it has no CP15). The IRQ and FIQ lines are
;;;; inputs the machine drives (ARM-IRQ-LINE, ARM-FIQ-LINE, 0 or 1): the
;;;; step takes FIQ, then IRQ, before the next instruction where the line
;;;; is 1 and CPSR.F or CPSR.I is 0 (ARM-TAKE-INTERRUPT).
;;;;
;;;; ARM-HALTED (0 or 1) is a wait for interrupt (CP15's c7, c0, 4 or the
;;;; WFI hint, or a machine's halt register): the step runs nothing until
;;;; the IRQ or FIQ line is 1, which clears it, masked or not.
;;;;
;;;; Exception return (ARM-EXCEPTION-RETURN, [ARMARM5] A2.6.10): CPSR :=
;;;; the mode's SPSR, the bank exchanged; the instruction writes the pc
;;;; (MOVS and SUBS pc, LDM with ^ and the pc, RFE: priv.lisp).

(in-package :isa.a32)

(defconstant +mode-usr+ #x10)
(defconstant +mode-fiq+ #x11)
(defconstant +mode-irq+ #x12)
(defconstant +mode-svc+ #x13)
(defconstant +mode-abt+ #x17)
(defconstant +mode-und+ #x1B)
(defconstant +mode-sys+ #x1F)

;; the exception vectors' offsets from the vector base ([ARMARM5] A2.6)
(defconstant +vec-reset+ #x00)
(defconstant +vec-undef+ #x04)
(defconstant +vec-svc+ #x08)
(defconstant +vec-pabt+ #x0C)
(defconstant +vec-dabt+ #x10)
(defconstant +vec-irq+ #x18)
(defconstant +vec-fiq+ #x1C)

;; (when-a32-has (feature...) form...): FORMS, top-level, only where one of the build's models has every FEATURE
(defmacro when-a32-has ((&rest features) &body forms)
  (if (apply #'a32-any-has features) `(progn ,@forms) nil))

;; ALUExceptionReturn and LDM's: CPSR := SPSR (ARM-EXCEPTION-RETURN), then
;; the pc := ADDRESS aligned for the state restored; UNPREDICTABLE in User
;; and System modes, before anything is written
(defmacro exception-return-to (address)
  (let ((a (gensym "A")))
    `(let ((,a ,address))
       (if (= (arm-exception-return cpu) 0)
           (raise :unpredictable)
           (branch-to (logand ,a (if (= (reg-field cpsr thumb) 1) #xFFFFFFFE #xFFFFFFFC)))))))

(when-a32-has (:privileged)

(defun arm-bank-of (mode)
  "the bank index of MODE: 0 User and System (and an invalid mode), 1 FIQ, 2 IRQ, 3 Supervisor, 4 Abort, 5 Undefined"
  (declare (type (unsigned-byte 32) mode))
  (let ((m (logand mode 31)))
    (cond ((= m +mode-fiq+) 1)
          ((= m +mode-irq+) 2)
          ((= m +mode-svc+) 3)
          ((= m +mode-abt+) 4)
          ((= m +mode-und+) 5)
          (t 0))))

(defun arm-mode (cpu)
  "the current mode, CPSR.M"
  (declare (type arm cpu))
  (logand (arm-cpsr cpu) 31))

;; CPSR.M := MODE, the register file changed to MODE's view
(defun arm-switch-mode (cpu mode)
  (declare (type arm cpu) (type (unsigned-byte 32) mode))
  (let ((old (arm-bank-of (arm-cpsr cpu))) (new (arm-bank-of mode)) (r (arm-r cpu)) (b (arm-bank cpu)))
    (setf (arm-cpsr cpu) (logior (logand (arm-cpsr cpu) #xFFFFFFE0) (logand mode 31)))
    (when (/= old new)
      (setf (aref b old) (aref r 13))
      (setf (aref b (+ 6 old)) (aref r 14))
      (when (or (= old 1) (= new 1))
        (let ((out (if (= old 1) 17 12)) (in (if (= new 1) 17 12)))
          (dotimes (i 5) (setf (aref b (+ out i)) (aref r (+ 8 i))))
          (dotimes (i 5) (setf (aref r (+ 8 i)) (aref b (+ in i))))))
      (setf (aref r 13) (aref b new))
      (setf (aref r 14) (aref b (+ 6 new))))))

(defun arm-write-cpsr (cpu value)
  "the CPSR whole: its mode's registers banked in, then VALUE"
  (declare (type arm cpu) (type (unsigned-byte 32) value))
  (arm-switch-mode cpu value)
  (setf (arm-cpsr cpu) value))

(defun arm-spsr-of (cpu)
  "the current mode's SPSR (0 in User and System modes, which have none)"
  (declare (type arm cpu))
  (let ((k (arm-bank-of (arm-cpsr cpu))))
    (if (= k 0) 0 (aref (arm-spsr cpu) k))))

(defun arm-set-spsr-of (cpu value)
  "the current mode's SPSR := VALUE (nothing in User and System modes)"
  (declare (type arm cpu) (type (unsigned-byte 32) value))
  (let ((k (arm-bank-of (arm-cpsr cpu))))
    (when (/= k 0) (setf (aref (arm-spsr cpu) k) value))))

;; User mode's register N (0-14) while any mode runs: LDM and STM with ^
(defun arm-user-r (cpu n)
  (declare (type arm cpu) (type (unsigned-byte 4) n))
  (let ((k (arm-bank-of (arm-cpsr cpu))))
    (cond ((and (/= k 0) (= n 13)) (aref (arm-bank cpu) 0))
          ((and (/= k 0) (= n 14)) (aref (arm-bank cpu) 6))
          ((and (= k 1) (>= n 8)) (aref (arm-bank cpu) (+ 4 n)))
          (t (aref (arm-r cpu) n)))))
(defun arm-set-user-r (cpu n value)
  (declare (type arm cpu) (type (unsigned-byte 4) n) (type (unsigned-byte 32) value))
  (let ((k (arm-bank-of (arm-cpsr cpu))))
    (cond ((and (/= k 0) (= n 13)) (setf (aref (arm-bank cpu) 0) value))
          ((and (/= k 0) (= n 14)) (setf (aref (arm-bank cpu) 6) value))
          ((and (= k 1) (>= n 8)) (setf (aref (arm-bank cpu) (+ 4 n)) value))
          (t (setf (aref (arm-r cpu) n) value)))))

;; R13 of MODE while any mode runs: SRS's stack pointer
(defun arm-mode-r13 (cpu mode)
  (declare (type arm cpu) (type (unsigned-byte 32) mode))
  (let ((k (arm-bank-of mode)))
    (if (= k (arm-bank-of (arm-cpsr cpu))) (aref (arm-r cpu) 13) (aref (arm-bank cpu) k))))
(defun arm-set-mode-r13 (cpu mode value)
  (declare (type arm cpu) (type (unsigned-byte 32) mode) (type (unsigned-byte 32) value))
  (let ((k (arm-bank-of mode)))
    (if (= k (arm-bank-of (arm-cpsr cpu)))
        (setf (aref (arm-r cpu) 13) value)
        (setf (aref (arm-bank cpu) k) value))))

(defun-each-model arm-enter-exception (:privileged) (cpu vector link)
  "enter the exception of VECTOR (+VEC-RESET+ ... +VEC-FIQ+) with LINK in its R14 (the header)"
  (declare (type arm cpu) (type (unsigned-byte 32) vector) (type (unsigned-byte 32) link))
  (let* ((mode (cond ((or (= vector +vec-reset+) (= vector +vec-svc+)) +mode-svc+)
                     ((= vector +vec-undef+) +mode-und+)
                     ((or (= vector +vec-pabt+) (= vector +vec-dabt+)) +mode-abt+)
                     ((= vector +vec-irq+) +mode-irq+)
                     (t +mode-fiq+)))
         (old (arm-cpsr cpu))
         (f (if (or (= vector +vec-reset+) (= vector +vec-fiq+)) #x40 0))
         (a (feature-case (:armv6 (if (or (= vector +vec-undef+) (= vector +vec-svc+)) 0 #x100)) (t 0))))
    (arm-switch-mode cpu mode)
    (setf (aref (arm-spsr cpu) (arm-bank-of mode)) old)
    (setf (aref (arm-r cpu) 14) link)
    ;; T and E cleared (E := SCTLR.EE, 0: no big-endian data here), I set, F and A as above
    (setf (arm-cpsr cpu) (logior (logand (arm-cpsr cpu) #xFFFFFDDF) #x80 f a))
    (setf (arm-pc cpu) (wrap 32 (+ (arm-vbase cpu) vector)))
    (setf (arm-exc cpu) 0)))

(defun-each-model arm-take-exception (:privileged) (cpu)
  "enter the exception the last step raised (its ARM-EXC): :illegal the undefined
   instruction's, :syscall SVC's, :breakpoint a prefetch abort's (BKPT), :alignment a
   data abort's; -> 1, or 0 for none or :unpredictable (the machine's choice)"
  (declare (type arm cpu))
  (let ((e (arm-exc cpu)) (pc (arm-pc cpu)))
    (cond ((= e +exc-illegal+) (of-model arm-enter-exception cpu +vec-undef+ (arm-npc cpu)) 1)
          ((= e +exc-syscall+) (of-model arm-enter-exception cpu +vec-svc+ (arm-npc cpu)) 1)
          ((= e +exc-breakpoint+) (of-model arm-enter-exception cpu +vec-pabt+ (wrap 32 (+ pc 4))) 1)
          ((= e +exc-alignment+) (of-model arm-enter-exception cpu +vec-dabt+ (wrap 32 (+ pc 8))) 1)
          (t 0))))

(defun-each-model arm-take-interrupt (:privileged) (cpu)
  "FIQ, else IRQ, where its line is 1 and CPSR.F or CPSR.I is 0: entered before the
   instruction at the pc -> 1; else 0"
  (declare (type arm cpu))
  (let ((c (arm-cpsr cpu)) (link (wrap 32 (+ (arm-pc cpu) 4))))
    (cond ((and (= (arm-fiq-line cpu) 1) (= (logand c #x40) 0)) (of-model arm-enter-exception cpu +vec-fiq+ link) 1)
          ((and (= (arm-irq-line cpu) 1) (= (logand c #x80) 0)) (of-model arm-enter-exception cpu +vec-irq+ link) 1)
          (t 0))))

(defun arm-exception-return (cpu)
  "CPSR := the mode's SPSR, its registers banked in -> 1; 0 in User and System modes,
   which have no SPSR (UNPREDICTABLE: the instruction raises)"
  (declare (type arm cpu))
  (let ((k (arm-bank-of (arm-cpsr cpu))))
    (if (= k 0)
        0
        (progn (arm-write-cpsr cpu (aref (arm-spsr cpu) k)) 1))))

(defun-each-model arm-reset (:privileged) (cpu)
  "the reset: Supervisor mode, A32, IRQ and FIQ masked, the pc at the vector base"
  (declare (type arm cpu))
  (of-model arm-enter-exception cpu +vec-reset+ 0))

) ; when-a32-has
