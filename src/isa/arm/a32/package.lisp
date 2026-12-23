;;;; package.lisp - the ISA.A32 package: AArch32's A32, T32 and T16 instructions at EL0 (docs/a32-from-sail.md).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.a32
  (:use :cl :core)
  (:export
    ;; the state (state.lisp)
    #:arm #:make-arm #:arm-p #:copy-arm #:arm-r #:arm-cpsr #:arm-pc #:arm-npc #:arm-exc
    #:arm-d #:arm-fpscr #:arm-tpidrurw #:arm-tpidruro #:arm-excl-on #:arm-clear-exclusive
    #:a32-counter #:host-a32-counter
    #:+exc-none+ #:+exc-illegal+ #:+exc-unpredictable+ #:+exc-syscall+ #:+exc-breakpoint+ #:+exc-alignment+
    ;; the encodings (defa.lisp, gen/enc.lisp)
    #:defa32enc #:defa32 #:deft32 #:deft16 #:a32-encoding #:a32-encodings
    ;; the guest role (exec.lisp)
    #:a32-execute #:t32-execute #:t16-execute #:a32-decode #:t32-decode #:t16-decode
    #:a32-uncond-execute #:a32-uncond-decode
    #:arm-step #:arm-run #:it-advance #:arm-step-of #:arm-take-exception-of #:arm-reset-of #:arm-handle-exception #:define-arm-swi-hooks
    ;; the privileged state of a model with :privileged (mode.lisp)
    #:arm-bank #:arm-spsr #:arm-irq-line #:arm-fiq-line #:arm-vbase #:arm-halted
    ;; CP15 of a model with :cp15 (cp15.lisp)
    #:arm-cp15 #:arm-cp15-written #:arm-cp15-read #:arm-cp15-write #:arm-tcm-base #:arm-tcm-size
    #:+cp15-control+ #:+cp15-dcacheable+ #:+cp15-icacheable+ #:+cp15-bufferable+ #:+cp15-dap+
    #:+cp15-region+ #:+cp15-dlock+ #:+cp15-ilock+ #:+cp15-dtcm+ #:+cp15-itcm+ #:+cp15-trace+
    #:+cp15-auxctrl+ #:+cp15-cpacr+ #:+cp15-ttbr0+ #:+cp15-ttbr1+ #:+cp15-ttbcr+ #:+cp15-dacr+
    #:+cp15-dfsr+ #:+cp15-ifsr+ #:+cp15-far+ #:+cp15-wfar+ #:+cp15-prrr+ #:+cp15-nmrr+ #:+cp15-fcse+
    #:+cp15-contextid+ #:+cp15-tpidrprw+ #:+cp15-mpidr+ #:+cp15-tlblock+
    #:+mode-usr+ #:+mode-fiq+ #:+mode-irq+ #:+mode-svc+ #:+mode-abt+ #:+mode-und+ #:+mode-sys+
    #:+vec-reset+ #:+vec-undef+ #:+vec-svc+ #:+vec-pabt+ #:+vec-dabt+ #:+vec-irq+ #:+vec-fiq+
    #:arm-mode #:arm-bank-of #:arm-switch-mode #:arm-write-cpsr #:arm-spsr-of #:arm-set-spsr-of
    #:arm-user-r #:arm-set-user-r #:arm-mode-r13 #:arm-set-mode-r13
    #:arm-enter-exception #:arm-take-exception #:arm-take-interrupt #:arm-exception-return #:arm-reset
    #:a32-has #:a32-models
    ;; a machine's bus (bus.lisp, XSPE_A32_BUS): defined again by the machine
    #:arm-bus-read8 #:arm-bus-read16 #:arm-bus-read32 #:arm-bus-read64
    #:arm-bus-write8 #:arm-bus-write16 #:arm-bus-write32 #:arm-bus-write64))

(in-package :isa.a32)

;;; The build's AArch32 models (cmake/models.cmake: XSPE_A32_MODELS; src/core/model.lisp): each model's file names
;;; the ISAs A32, T32 and T16; the first model listed keeps those names, a later one (a machine's second CPU: the
;;; DS's ARM7 after its ARM9) gets A32-<NAME>, T32-<NAME> and T16-<NAME>, so the list's order decides the names
;;; (the recompiler's and every single-model build's are the first's). DEFA32, DEFT32 and DEFT16 (defa.lisp)
;;; define each instruction once a model, its body resolved for that model's features; each model has its
;;; executors and its step (exec.lisp: ARM-STEP-OF). They share one state, ARM.
(define-model-family a32)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32-models () (family-models 'a32))

  (defun a32-isa (set model)
    "the ISA of instruction set SET (A32, T32 or T16) in MODEL (nil: the build's first model)"
    (if model (model-isa-of model set) set))

  (defun a32-set-of (isa)
    "the instruction set (A32, T32 or T16) of an AArch32 ISA"
    (or (find isa '(a32 t32 t16))
        (loop for m in (a32-models)
              thereis (find-if (lambda (set) (eq (model-isa-of m set) isa)) '(a32 t32 t16)))
        (error "~S is no AArch32 ISA" isa))))
