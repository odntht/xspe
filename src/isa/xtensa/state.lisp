;;;; state.lisp - the Xtensa state: the address registers and their window, the special registers, control flow, exceptions, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [XTISA] 3.3 (the core's registers), 4.3 and 4.4 (the options'),
;;;; 5.3 (the special registers and their numbers), [QEMUXT] cpu.h for
;;;; the numbers and the PS fields.
;;;;
;;;; The slots, one struct for every configuration (a model uses the ones
;;;; its options have):
;;;;
;;;;   ar           a0-a15 as the instructions name them: the current
;;;;                window's view (below)
;;;;   phys         the physical address registers AR[0 .. NAREG-1] of the
;;;;                Windowed Register Option (NAREG, the model's :nareg, 32
;;;;                or 64), behind the view
;;;;   pc npc taken the instruction, the next one, 1 when the instruction
;;;;                was a taken branch (the loop-back test, exec.lisp)
;;;;   sar          the shift amount register, 6 bits [XTISA] 3.3.2
;;;;   lbeg lend lcount          the Loop Option [XTISA] 4.3.2
;;;;   br           the 16 boolean registers b0-b15 of the Boolean Option
;;;;                [XTISA] 4.3.10, bit n is bn
;;;;   scompare1    the Conditional Store Option [XTISA] 4.3.13
;;;;   acclo acchi m             the MAC16 Option [XTISA] 4.3.7: the 40-bit
;;;;                accumulator is acchi bits 7..0 || acclo; acchi holds
;;;;                bits 39..32 sign-extended to 32 bits, as RSR.ACCHI
;;;;                reads them ([QEMUXT] translate.c, translate_wsr_acchi
;;;;                and translate_mac16); m holds m0-m3
;;;;   windowbase windowstart    the Windowed Register Option [XTISA] 4.7.1
;;;;   ps           the processor state [XTISA] 4.4.1.3: INTLEVEL 3..0,
;;;;                EXCM 4, UM 5, RING 7..6, OWB 11..8, CALLINC 17..16,
;;;;                WOE 18 ([QEMUXT] cpu.h PS_*)
;;;;   epc eps excsave           indexed by the level 1 to 7: EPC1 and
;;;;                EXCSAVE1 of the Exception Option, the others of the
;;;;                High-Priority Interrupt Option (eps 0 and 1 unused)
;;;;   depc exccause excvaddr vecbase           the Exception Option and the
;;;;                Relocatable Vector Option [XTISA] 4.4.1, 4.4.3
;;;;   interrupt intenable       the Interrupt Option [XTISA] 4.4.4: the
;;;;                pending bits (RSR.INTERRUPT, written by WSR.INTSET and
;;;;                WSR.INTCLEAR and by the machine's lines) and the enables
;;;;   misc         MISC0-MISC3 of the Miscellaneous Special Registers Option
;;;;   exc faddr    an exception left by an instruction, and its address
;;;;                (EXCVADDR once delivered, exec.lisp)
;;;;   stop refused 1 while WAITI waits, 3 when refused; what was refused
;;;;
;;;; The register window. Physical register AR[i] for a0-a15 is
;;;; phys[(WindowBase*4 + i) mod NAREG] [XTISA] 4.7.1.2. As IA-64's register
;;;; stack (src/isa/ia64/frame.lisp) and QEMU (win_helper.c), the state
;;;; keeps the current window as the plain register file ar, so an
;;;; instruction reads and writes aN as a plain register; an instruction
;;;; that moves the window (ENTRY, RETW, ROTW, WSR.WINDOWBASE, RFWO, RFWU, a
;;;; window exception) writes the view back to phys and reads the new
;;;; view (XTENSA-ROTATE). A configuration without the option has ar alone.
;;;;
;;;; The window overflow check [XTISA] 4.7.1.3: before an instruction that
;;;; names an AR of the quad q (a4-a7: 1, a8-a11: 2, a12-a15: 3) runs,
;;;; when CWOE is 1 and one of WindowStart[WindowBase+1 .. WindowBase+q] is
;;;; set, the instruction raises a window overflow instead (defxt.lisp's
;;;; :ar option, WINDOW-CHECK). CWOE is PS.WOE, or 0 while PS.EXCM is 1
;;;; [XTISA] 4.4.1.8.

(in-package :isa.xtensa)

(defstruct (xtensa (:conc-name xtensa-))
  (ar (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (phys (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (taken 0 :type (unsigned-byte 8))
  (sar 0 :type (unsigned-byte 32))
  (lbeg 0 :type (unsigned-byte 32))
  (lend 0 :type (unsigned-byte 32))
  (lcount 0 :type (unsigned-byte 32))
  (br 0 :type (unsigned-byte 32))
  (scompare1 0 :type (unsigned-byte 32))
  (acclo 0 :type (unsigned-byte 32))
  (acchi 0 :type (unsigned-byte 32))
  (m (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (windowbase 0 :type (unsigned-byte 32))
  (windowstart 1 :type (unsigned-byte 32))
  (ps #x1F :type (unsigned-byte 32))
  (epc (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (eps (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (excsave (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (depc 0 :type (unsigned-byte 32))
  (exccause 0 :type (unsigned-byte 32))
  (excvaddr 0 :type (unsigned-byte 32))
  (vecbase 0 :type (unsigned-byte 32))
  (interrupt 0 :type (unsigned-byte 32))
  (intenable 0 :type (unsigned-byte 32))
  (misc (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (litbase 0 :type (unsigned-byte 32))
  (ptevaddr 0 :type (unsigned-byte 32))
  (rasid #x04030201 :type (unsigned-byte 32))
  (itlbcfg 0 :type (unsigned-byte 32))
  (dtlbcfg 0 :type (unsigned-byte 32))
  (itlb-v (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (itlb-p (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (dtlb-v (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (dtlb-p (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (memctl 0 :type (unsigned-byte 32))
  (ibreakenable 0 :type (unsigned-byte 32))
  (ddr 0 :type (unsigned-byte 32))
  (ibreaka (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (dbreaka (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (dbreakc (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (debugcause 0 :type (unsigned-byte 32))
  (icount 0 :type (unsigned-byte 32))
  (icountlevel 0 :type (unsigned-byte 32))
  (configid0 0 :type (unsigned-byte 32))
  (configid1 0 :type (unsigned-byte 32))
  (prid 0 :type (unsigned-byte 32))
  (cpenable 0 :type (unsigned-byte 32))
  (ccount 0 :type (unsigned-byte 32))
  (ccompare (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (3)))
  (threadptr 0 :type (unsigned-byte 32))
  (er (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (fr (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (fcr 0 :type (unsigned-byte 32))
  (fsr 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (faddr 0 :type (unsigned-byte 32))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

;;; ---- the model --------------------------------------------------------------------
;;;
;;; One configuration per build (XSPE_XTENSA_MODEL, model/<name>.lisp).
;;; At transpile time:

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun xt-prop (key)
    "the build's model's property KEY"
    (model-prop (isa-model 'xtensa) key))

  (defun xt-model-has (feature)
    "does the build's configuration have option FEATURE?"
    (model-has-all (isa-model 'xtensa) (list feature)))

  (defun xt-model-value (key) (xt-prop key))

  (defun xt-undescribed-p (option)
    "is OPTION configured but not described (refused)?"
    (and (member option (xt-prop :undescribed)) t))

  (defun xt-nareg () (xt-prop :nareg))

  (defun xt-nquad ()
    "the number of windows of four registers: NAREG / 4"
    (floor (xt-prop :nareg) 4))

  (defun xt-big-p () (eq (xt-prop :endian) :big))

  (defun xt-level-mask (level)
    "the INTERRUPT bits of the interrupts of LEVEL"
    (loop for l in (xt-prop :int-levels) for i from 0
          when (= l level) sum (ash 1 i)))

  (defun xt-type-mask (&rest types)
    "the INTERRUPT bits of the interrupts of TYPES"
    (loop for ty in (xt-prop :int-types) for i from 0
          when (member ty types) sum (ash 1 i)))

  (defun xt-max-level ()
    "the highest level an interrupt or an EPC of the configuration has"
    (max (xt-prop :nlevels) (xt-prop :nmi-level))))

;;; ---- registers -------------------------------------------------------------------
;;;
;;; docs/norm.md, topics 1 and 2.

(defregs xtensa
  (ar :count 16 :width 32 :role :gpr)
  (phys :count 64 :width 32)
  (taken :width 1 :storage 8 :scratch t)
  (sar :width 6 :storage 32)
  (lbeg :width 32) (lend :width 32) (lcount :width 32)
  (br :width 16 :storage 32)
  (scompare1 :width 32)
  (acclo :width 32) (acchi :width 32)
  (m :count 4 :width 32)
  (windowbase :width 4 :storage 32)
  (windowstart :width 16 :storage 32)
  (ps :width 19 :storage 32 :role :flags :codes ()
      :fields ((intlevel 0 4) (excm 4) (um 5) (ring 6 2) (owb 8 4) (callinc 16 2) (woe 18)))
  (epc :count 8 :width 32) (eps :count 8 :width 32) (excsave :count 8 :width 32)
  (depc :width 32) (exccause :width 32) (excvaddr :width 32) (vecbase :width 32)
  (interrupt :width 32) (intenable :width 32)
  (misc :count 4 :width 32)
  (litbase :width 32)
  (ptevaddr :width 32) (rasid :width 32) (itlbcfg :width 32) (dtlbcfg :width 32)
  (itlb-v :count 64 :width 32) (itlb-p :count 64 :width 32)
  (dtlb-v :count 64 :width 32) (dtlb-p :count 64 :width 32)
  (memctl :width 32)
  (ibreakenable :width 32) (ddr :width 32)
  (ibreaka :count 2 :width 32) (dbreaka :count 2 :width 32) (dbreakc :count 2 :width 32)
  (debugcause :width 32) (icount :width 32) (icountlevel :width 32)
  (configid0 :width 32) (configid1 :width 32) (prid :width 32)
  (cpenable :width 32)
  (ccount :width 32) (ccompare :count 3 :width 32)
  (threadptr :width 32)
  (er :count 256 :width 32)
  (fr :count 16 :width 64) (fcr :width 32) (fsr :width 32))

;; a PS field's value
(defmacro ps-field (f) `(reg-field ps ,f))

;; CWOE [XTISA] 4.4.1.8: PS.WOE, or 0 while PS.EXCM is 1
(defmacro cwoe () `(if (= (ps-field excm) 1) 0 (ps-field woe)))

;; CRING [XTISA] 4.4.1.8: PS.RING with the MMU Option's rings and PS.EXCM
;; 0, else 0
(defmacro cring ()
  (if (xt-model-has :rings)
      `(if (= (ps-field excm) 1) 0 (ps-field ring))
      0))

;; BODY in ring 0, else a privileged instruction exception [XTISA] 4.4.1.5
;; ("PrivilegedCause"); a configuration without rings is always in ring 0
(defmacro privileged (&body body)
  (if (xt-model-has :rings)
      `(if (/= (cring) 0) (raise :privileged) (progn ,@body))
      `(progn ,@body)))

;; NAREG / 4, the number of windows
(defmacro nquad () (xt-nquad))

;; the PS bits a write keeps [QEMUXT] translate.c translate_wsr_ps: INTLEVEL,
;; EXCM, UM, OWB, CALLINC, WOE, and RING with the rings
(defmacro ps-mask () (if (xt-model-has :rings) #x70FFF #x70F3F))

;; WindowStart's bit of the window I (modulo NAREG/4)
(defmacro ws-bit (i) `(bit-at (reg windowstart) (mod ,i ,(xt-nquad))))

;; the window I, modulo NAREG/4
(defmacro wb-wrap (i) `(mod ,i ,(xt-nquad)))

;; the window overflow test [XTISA] 4.7.1.3 for an instruction whose highest
;; AR is in quad Q: CWOE is 1 and one of WindowStart[WindowBase+1 ..
;; WindowBase+Q] is set
(defmacro window-overflow-p (q)
  (let ((n (xt-nquad)) (g (gensym "Q")))
    `(let ((,g ,q))
       (and (= (cwoe) 1) (> ,g 0)
            (/= 0 (logand (rotr ,n (reg windowstart) (wb-wrap (+ (reg windowbase) 1)))
                          (ones ,g)))))))

;; BODY, unless the window overflow test of quad Q raises (Windowed
;; Register Option); without the option, BODY
(defmacro window-check (q &body body)
  (if (xt-model-has :windowed)
      `(if (window-overflow-p ,q) (raise :window-overflow) (progn ,@body))
      `(progn ,@body)))

;; move the window to TO [XTISA] 4.7.1.2: the view a0-a15 written back to
;; the physical registers of the window WindowBase, WindowBase <- TO, the
;; view read from TO's (header). The physical register of aI in window W
;; is phys[(4 W + I) mod NAREG].
(defun xtensa-rotate (cpu to)
  (declare (type xtensa cpu) (type (unsigned-byte 32) to))
  (with-isa (xtensa)
    (let ((from (* 4 (reg windowbase))))
      (dotimes (i 16)
        (set-reg phys (mod (+ from i) (model-value :nareg)) (reg ar i))))
    (set-reg windowbase (wb-wrap to))
    (let ((base (* 4 (reg windowbase))))
      (dotimes (i 16)
        (set-reg ar i (reg phys (mod (+ base i) (model-value :nareg))))))
    0))

;;; ---- control flow ------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 4. No delay slots. An instruction is 2 or 3 bytes
;;; (the Code Density Option's 16-bit instructions, defxt.lisp), so the
;;; step gives the length (:insn-bytes :variable) and npc is the next
;;; instruction: the link of a call is npc.

(defcontrol xtensa :pc (xtensa-pc cpu) :npc (xtensa-npc cpu) :addr-width 32 :insn-bytes :variable
  :rel-base :pc)

;; a taken branch or jump to TARGET: the loop-back of the Loop Option does
;; not follow a taken branch [XTISA] 4.3.2.4 (exec.lisp)
(defmacro jump (target)
  `(progn (set-reg taken 1) (branch-to ,target) nil))

;;; ---- exceptions --------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3, with the kinds of Xtensa beyond the standard
;;; ones: :alloca (MOVSP's AllocaCause), :window-overflow and
;;; :window-underflow (the window exceptions of [XTISA] 4.7.1.3 and RETW),
;;; :not-described (a refusal). The step delivers them (exec.lisp); a
;;; body raises and writes nothing else (:exit leaves the body).

(defconstant +exc-illegal+ 1)            ; IllegalInstructionCause (0)
(defconstant +exc-syscall+ 2)            ; SyscallCause (1)
(defconstant +exc-alloca+ 3)             ; AllocaCause (5)
(defconstant +exc-divide+ 4)             ; IntegerDivideByZeroCause (6)
(defconstant +exc-privileged+ 5)         ; PrivilegedCause (8)
(defconstant +exc-alignment+ 6)          ; LoadStoreAlignmentCause (9)
(defconstant +exc-window-overflow+ 7)    ; WindowOverflow4, 8 or 12
(defconstant +exc-window-underflow+ 8)   ; WindowUnderflow4, 8 or 12
(defconstant +exc-refused+ 9)            ; not described yet: the step stops
(defconstant +exc-debug+ 10)             ; BREAK / BREAK.N debug exception
(defconstant +exc-cp0-disabled+ 11)      ; Coprocessor0Disabled (cause 32)

;;; what a refusal names (xtensa-refused)
(defconstant +refused-option+ 1)         ; an instruction of an option configured but not described
(defconstant +refused-sr+ 2)             ; a special register of such an option
(defconstant +refused-delivery+ 3)       ; an exception the configuration cannot deliver (no Exception Option)

(defexceptions xtensa :place (xtensa-exc cpu)
  :record ((:address (xtensa-faddr cpu) 32))
  :exit (return-from xt-sem 0)
  :kinds ((:illegal +exc-illegal+) (:syscall +exc-syscall+) (:alloca +exc-alloca+)
          (:divide-error +exc-divide+) (:privileged +exc-privileged+) (:alignment +exc-alignment+)
          (:window-overflow +exc-window-overflow+) (:window-underflow +exc-window-underflow+)
          (:not-described +exc-refused+) (:debug +exc-debug+) (:cp0-disabled +exc-cp0-disabled+)))

;; refuse what is not described yet: WHAT (a +refused-...+) recorded, the
;; step stops; never a silent wrong result (CLAUDE.md)
(defmacro refuse (what)
  `(progn (setf (xtensa-refused cpu) ,what) (raise :not-described)))

;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: the configuration's byte order (msbFirst
;;; [XTISA] 3.5.1), 32-bit addresses. No MMU and no Region Translation is
;;; described: a virtual address is the physical address [XTISA] 3.5.1.
;;;
;;; An access of N bits at an address that is not a multiple of N/8:
;;; with the Unaligned Exception Option a LoadStoreAlignment exception
;;; with EXCVADDR the address; without it, "the two least significant bits
;;; of the address are ignored" [XTISA] 6, L32I (the same for L16UI,
;;; L16SI, S16I and S32I).

(defmem xtensa :order (model-value :endian) :addr-width 32)

;; BODY with A the N-bit access's address ADDR, after the alignment test
(defmacro with-ea ((a n addr) &body body)
  (let ((low (1- (floor n 8))))
    (cond ((= low 0) `(let ((,a (wrap 32 ,addr))) ,@body))
          ((xt-model-has :unaligned-exception)
           `(let ((,a (wrap 32 ,addr)))
              (if (/= (logand ,a ,low) 0) (raise :alignment :address ,a) (progn ,@body))))
          (t `(let ((,a (logandc2 (wrap 32 ,addr) ,low))) ,@body)))))
