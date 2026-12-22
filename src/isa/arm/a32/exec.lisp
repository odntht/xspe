;;;; exec.lisp - AArch32 as a guest: the executors, the decoders, the step with its IT block, and the run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.a32)

(defun arm-illegal (cpu insn)
  (declare (type arm cpu) (ignore insn))
  (with-isa (a32) (raise :illegal)))

;; each model's (package.lisp): the build's first model's under these names, another's under NAME-<model>
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32-model-name (base model)
    "BASE's name for MODEL: BASE for the build's first model, BASE-<MODEL> for another"
    (if (or (null (a32-models)) (null model) (string= (symbol-name model) (symbol-name (first (a32-models)))))
        base
        (intern (format nil "~A-~A" (symbol-name base) (symbol-name model)) :isa.a32))))
(with-family-models (m a32)
  `(progn
     ,@(loop for (name set) in '((a32-execute a32) (t32-execute t32) (t16-execute t16))
             for isa = (a32-isa set m) for bits = (isa-word-bits (find-isa isa))
             collect (if (a32-counts-p m)
                         ;; the executor with each instruction's internal cycles after it (cycles.lisp)
                         `(defun ,(a32-model-name name m) (cpu insn)
                            (declare (type arm cpu) (type (unsigned-byte ,bits) insn))
                            (with-isa (,isa)
                              ,(decode-tree (isa-insn-list isa) 0
                                            (lambda (i) (a32-counted i m `(,(insn-fn i) cpu insn)))
                                            '(arm-illegal cpu insn))))
                         `(define-executor ,(a32-model-name name m) ,isa :illegal arm-illegal)))
     (define-decoder ,(a32-model-name 'a32-decode m) ,(a32-isa 'a32 m))
     (define-decoder ,(a32-model-name 't32-decode m) ,(a32-isa 't32 m))
     (define-decoder ,(a32-model-name 't16-decode m) ,(a32-isa 't16 m))))

;; A word with cond 1111 is the unconditional space's (Arm ARM F4.1): the
;; encodings that fix bits 31-28 to 1111. The decoder of all of A32 can
;; take a conditional encoding for one, when the two fix as many bits (TST
;; (immediate) and VHSUB), and that encoding's cond 1111 is UNDEFINED; so
;; the step decodes such a word among the unconditional encodings alone.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32-uncond-insns (isa)
    (remove-if-not (lambda (i) (and (= (ldb (byte 4 28) (insn-mask i)) 15) (= (ldb (byte 4 28) (insn-match i)) 15)))
                   (isa-insn-list isa))))
(with-family-models (m a32)
  `(progn
     (defun ,(a32-model-name 'a32-uncond-execute m) (cpu insn)
       (declare (type arm cpu) (type (unsigned-byte 32) insn))
       ,(decode-tree (a32-uncond-insns (a32-isa 'a32 m)) 0 (lambda (i) `(,(insn-fn i) cpu insn)) '(arm-illegal cpu insn)))
     (defun ,(a32-model-name 'a32-uncond-decode m) (insn)
       (declare (type (unsigned-byte 32) insn))
       ,(decode-tree (a32-uncond-insns (a32-isa 'a32 m)) 0 (lambda (i) (insn-index i)) -1))))

;; One instruction of the set CPSR.T selects (Arm ARM E1.2). A32: the word
;; at the pc, which must be word-aligned (a BX to an A32 address with bit 1
;; set leaves one that is not: the fetch raises :alignment, the PC
;; alignment fault; on the ARM7TDMI, :fetch-aligns, it takes the word below,
;; and the pc and R15 keep the bit). Thumb: a first halfword whose bits 15-11 are 11101,
;; 11110 or 11111 starts a 32-bit instruction (Arm ARM F3.1), the second
;; halfword its low bits. After a Thumb instruction that ran in an IT block
;; (ITSTATE<3:0> not 0 before it), the step advances ITSTATE
;; (AArch32_ITAdvance): IT itself runs outside one, so the ITSTATE it
;; writes is kept for the next instruction; an instruction that raises
;; leaves it, as the rest of the state.
;; AArch32_ITAdvance: ITSTATE after an instruction of an IT block (its
;; ITSTATE IT, ITSTATE<3:0> not 0): the block ends after the last, else the
;; mask moves up by one. The step and the recompiler (which follows the IT
;; block when it translates) share it.
(defun it-advance (it)
  (declare (type (unsigned-byte 8) it))
  (if (= (logand it 7) 0) 0 (logior (logand it #xE0) (logand (ash it 1) 31))))

;; does a Thumb halfword HW start a 32-bit instruction? Bits 15-11 11101,
;; 11110 or 11111 (Arm ARM F3.1), on a model with Thumb-2; before ARMv6T2
;; every Thumb instruction is a halfword, BL's and BLX's halves too
;; (arch.lisp, :bl-halves). A constant of the model: the step and the
;; recompiler's fetch share it. The model is the ISA's in scope (each
;; model's step), else the build's first (the recompiler's).
(defmacro thumb32-first-p (hw &environment env)
  (if (a32-has-in env :thumb2) `(>= (ash ,hw -11) #b11101) nil))

;; one instruction (ARM-STEP's body), on MODEL's executors
(defmacro arm-step-insn (&optional model)
  `(let ((pc (arm-pc cpu)))
      (if (= (reg-field cpsr thumb) 0)
          (if (feature-case (:fetch-aligns nil) (t (/= (logand pc 3) 0)))
              (raise :alignment)
              (let ((insn (mem 32 (feature-case (:fetch-aligns (logand pc #xFFFFFFFC)) (t pc)))))
                (step-begin 4)
                (if (= (ash insn -28) 15)
                    (,(a32-model-name 'a32-uncond-execute model) cpu insn)
                    (,(a32-model-name 'a32-execute model) cpu insn))
                (when (= (arm-exc cpu) 0) (step-end) ,@(a32-count-refill-form model 4))))
          ;; no IT block on a model with no Thumb-2: those CPSR bits are no ITSTATE there
          (let* ((hw (mem 16 pc)) (it (feature-case (:thumb2 (itstate)) (t 0))) (in-block (/= (logand it 15) 0)))
            (if (thumb32-first-p hw)
                (let ((insn (logior (ash hw 16) (mem 16 (wrap 32 (+ pc 2))))))
                  (step-begin 4)
                  (,(a32-model-name 't32-execute model) cpu insn))
                (progn
                  (step-begin 2)
                  (,(a32-model-name 't16-execute model) cpu hw)))
            (when (= (arm-exc cpu) 0)
              (when in-block
                (set-itstate (it-advance it)))
              (step-end)
              ;; the models with counts have no 32-bit Thumb instruction
              ,@(a32-count-refill-form model 2))))))

;; a privileged model (mode.lisp) takes a pending FIQ or IRQ instead of the
;; instruction: the interrupt is the step. Halted (a wait for interrupt,
;; ARM-HALTED), it runs nothing until the IRQ or FIQ line is 1, which
;; wakes it whether or not CPSR.I or F masks it ([ARMARM7] B1.8.13). Each
;; model has its step: ARM-STEP the build's first's, (ARM-STEP-OF model cpu)
;; another's.
(with-family-models (m a32)
  `(defun ,(a32-model-name 'arm-step m) (cpu)
     (declare (type arm cpu))
     (with-isa (,(a32-isa 'a32 m))
       (feature-case
         (:privileged
          ;; both lines 0, as before nearly every instruction: no interrupt to look for, and a halted CPU stays so
          (when (if (= (logior (arm-irq-line cpu) (arm-fiq-line cpu)) 0)
                    (= (arm-halted cpu) 0)
                    (progn (setf (arm-halted cpu) 0) (= (arm-take-interrupt cpu) 0)))
            (arm-step-insn ,m)))
         (t (arm-step-insn ,m))))))

;; (arm-step-of model cpu): one step of CPU on MODEL, one of the build's AArch32 models
(defmacro arm-step-of (model cpu)
  (unless (member (symbol-name model) (a32-models) :key #'symbol-name :test #'string=)
    (error "ARM-STEP-OF: ~(~A~) is not one of the build's AArch32 models (~{~(~A~)~^ ~})" model (a32-models)))
  `(,(a32-model-name 'arm-step model) ,cpu))

(defmacro arm-handle-exception (cpu (&key swi (vectors t)) &body fault)
  "After ARM-STEP, intercept SVC when SWI names a hook dispatcher. Other
exceptions enter the guest vectors when enabled. FAULT handles any left over."
  `(when (/= (arm-exc ,cpu) 0)
     (cond
       ,@(when swi
           `(((= (arm-exc ,cpu) +exc-syscall+)
              ;; STEP-BEGIN already computed the ARM or Thumb fall-through.
              (let* ((pc (arm-pc ,cpu))
                     (imm (if (logbitp 5 (arm-cpsr ,cpu))
                              (arm-bus-read8 pc) (logand (arm-bus-read32 pc) #xFFFFFF))))
                (declare (type u32 pc imm))
                (setf (arm-pc ,cpu) (arm-npc ,cpu) (arm-exc ,cpu) 0)
                (,swi ,cpu imm)))))
       ,@(when vectors `(((/= (arm-take-exception ,cpu) 0) nil)))
       (t ,@fault))))

(defmacro define-arm-swi-hooks (name cpu at prefix)
  "AAPCS32 hooks selected by the low byte of the SVC immediate."
  `(define-swi-hook-macro ,name :abi :aapcs32 :at ,at :prefix ,prefix
     :package ,(package-name (symbol-package name)) :outcomes (:go :ended)
     :cpu-sym ,cpu :cpu-type arm :arg-type u32
     :reg-form (lambda (idx) (list 'aref '(arm-r ,cpu) idx))
     :stack-form (lambda (off) (list 'arm-bus-read32 (list 'wrap 32 (list '+ '(aref (arm-r ,cpu) 13) off))))
     :ret-form (lambda (place val) (list 'setf (list 'aref '(arm-r ,cpu) (second place)) (list 'wrap 32 val)))))

;; step until pc = STOP, an exception, or MAX steps; -> the steps run
(defun arm-run (cpu stop max)
  (declare (type arm cpu) (type (unsigned-byte 32) stop) (type (unsigned-byte 32) max))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (= (arm-pc cpu) stop) (/= (arm-exc cpu) 0) (>= n max)) (return n))
      (arm-step cpu)
      (setq n (+ n 1)))))
