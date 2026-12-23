;;;; bpmp_irq_wake.lisp - BPMP ARM7TDMI EVP SWI/UND dispatch, FLOW_CTLR wake with IRQ masking, FIQ routing, and reset tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-bpmp-irq-wake
  (:use :cl :core :lib :isa.a32 :sys.nx.soc :sys.nx.bpmp))
(in-package :test-nx-bpmp-irq-wake)

(defconstant +all+ #xFFFFFFFF)
(defconstant +iram-entry+ #x40010000)
(defconstant +iram-und+ #x40010040)
(defconstant +iram-swi+ #x40010080)
(defconstant +iram-irq+ #x400100C0)
(defconstant +iram-fiq+ #x40010100)
(defconstant +lic0+ #x60004000)
(defconstant +flow-halt-cop+ #x60007004)
(defconstant +evp-cop-und+ #x6000F204)
(defconstant +evp-cop-swi+ #x6000F208)
(defconstant +evp-cop-irq+ #x6000F218)
(defconstant +evp-cop-fiq+ #x6000F21C)

(defun w32 (pa v) (soc-write32 pa v +all+))

(defun check (label got want)
  (if (equal got want)
      (progn (host-write-string "ok ") (host-write-string label) (host-newline))
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun run-bpmp-irq-wake-tests ()
  ;; 1) SWI with EVP_COP_SWI_VECTOR=0 stops with *bpmp-stop*=3
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-entry+ #xEF000000) ; SWI #0
  (bpmp-run-frame 2)
  (check "bpmp swi: zero EVP vector stops with exc=syscall"
         (list *bpmp-stop* (arm-exc *bpmp*) (arm-pc *bpmp*))
         (list 3 +exc-syscall+ +iram-entry+))

  ;; 2) SWI with non-zero EVP_COP_SWI_VECTOR saves SPSR/LR, enters SVC, jumps to EVP handler
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-entry+ #xEF000000) ; SWI #0
  (w32 +iram-swi+ #xE3A04011)   ; MOV R4, #0x11
  (w32 +evp-cop-swi+ +iram-swi+)
  (arm-write-cpsr *bpmp* +mode-usr+)
  (bpmp-run-frame 1)
  (check "bpmp swi: EVP dispatch saves SPSR/LR and enters SVC"
         (list *bpmp-stop*
               (arm-mode *bpmp*)
               (arm-cpsr *bpmp*)
               (arm-spsr-of *bpmp*)
               (aref (arm-r *bpmp*) 14)
               (arm-pc *bpmp*))
         (list 1 +mode-svc+ #x93 +mode-usr+ (+ +iram-entry+ 4) +iram-swi+))
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 2)
  (check "bpmp swi: EVP handler executes R4=0x11"
         (list (aref (arm-r *bpmp*) 4) (arm-pc *bpmp*))
         (list #x11 (+ +iram-swi+ 4)))

  ;; 3) UND with EVP_COP_UNDEF_VECTOR=0 stops with *bpmp-stop*=3
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-entry+ #xE7F000F0) ; UDF #0
  (bpmp-run-frame 2)
  (check "bpmp und: zero EVP vector stops with exc=illegal"
         (list *bpmp-stop* (arm-exc *bpmp*) (arm-pc *bpmp*))
         (list 3 +exc-illegal+ +iram-entry+))

  ;; 4) UND with non-zero EVP_COP_UNDEF_VECTOR saves SPSR/LR, enters UND, jumps to EVP handler
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-entry+ #xE7F000F0) ; UDF #0
  (w32 +iram-und+ #xE3A05022)   ; MOV R5, #0x22
  (w32 +evp-cop-und+ +iram-und+)
  (arm-write-cpsr *bpmp* +mode-usr+)
  (bpmp-run-frame 1)
  (check "bpmp und: EVP dispatch saves SPSR/LR and enters UND"
         (list *bpmp-stop*
               (arm-mode *bpmp*)
               (arm-cpsr *bpmp*)
               (arm-spsr-of *bpmp*)
               (aref (arm-r *bpmp*) 14)
               (arm-pc *bpmp*))
         (list 1 +mode-und+ #x9B +mode-usr+ (+ +iram-entry+ 4) +iram-und+))
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 2)
  (check "bpmp und: EVP handler executes R5=0x22"
         (list (aref (arm-r *bpmp*) 5) (arm-pc *bpmp*))
         (list #x22 (+ +iram-und+ 4)))

  ;; 5) FLOW_CTLR halt/wake: stays halted without IRQ; pending IRQ wakes FLOW even when CPSR.I=1 (masked),
  ;;    then dispatches EVP_COP_IRQ_VECTOR once CPSR.I=0
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-entry+ #xE3A00001) ; MOV R0, #1
  (w32 +iram-irq+ #xE3A06033)   ; MOV R6, #0x33
  (w32 +evp-cop-irq+ +iram-irq+)
  (arm-write-cpsr *bpmp* #xD3)  ; SVC, I=1, F=1
  (w32 +flow-halt-cop+ #x40000000)
  (bpmp-run-frame 2)
  (check "bpmp flow: stays halted with no COP IRQ"
         (list (flow-cop-halted-p) (arm-irq-line *bpmp*) (arm-pc *bpmp*) (aref (arm-r *bpmp*) 0))
         (list 1 0 +iram-entry+ 0))

  (w32 (+ +lic0+ #x18) #x20)    ; FIR_SET bit 5
  (w32 (+ +lic0+ #x34) #x20)    ; COP_IER_SET bit 5
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 3)
  (check "bpmp irq: wake with I=1 clears FLOW halt without vectoring"
         (list (flow-cop-halted-p) (arm-irq-line *bpmp*) (arm-mode *bpmp*) (aref (arm-r *bpmp*) 0) (arm-pc *bpmp*))
         (list 0 1 +mode-svc+ 1 (+ +iram-entry+ 4)))

  (arm-write-cpsr *bpmp* #x53)  ; SVC, I=0, F=1
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 4)
  (check "bpmp irq: unmasking I=0 vectors via EVP_COP_IRQ_VECTOR"
         (list (arm-mode *bpmp*) (arm-spsr-of *bpmp*) (aref (arm-r *bpmp*) 14) (arm-pc *bpmp*))
         (list +mode-irq+ #x53 (+ +iram-entry+ 8) +iram-irq+))
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 5)
  (check "bpmp irq: handler executes R6=0x33"
         (list (aref (arm-r *bpmp*) 6) (arm-pc *bpmp*))
         (list #x33 (+ +iram-irq+ 4)))

  ;; 6) LIC COP_IEP_CLASS routes bit 6 to FIQ, wakes FLOW halt, dispatches EVP_COP_FIQ_VECTOR when F=0
  (soc-reset)
  (bpmp-reset +iram-entry+)
  (w32 +iram-fiq+ #xE3A07044)   ; MOV R7, #0x44
  (w32 +evp-cop-fiq+ +iram-fiq+)
  (arm-write-cpsr *bpmp* #x93)  ; SVC, I=1, F=0
  (w32 +flow-halt-cop+ #x40000000)
  (w32 (+ +lic0+ #x3C) #x40)    ; COP_IEP_CLASS bit 6 -> FIQ
  (w32 (+ +lic0+ #x18) #x40)    ; FIR_SET bit 6
  (w32 (+ +lic0+ #x34) #x40)    ; COP_IER_SET bit 6
  (bpmp-run-frame 1)
  (check "bpmp fiq: COP_IEP_CLASS FIQ wakes FLOW halt and vectors via EVP"
         (list (flow-cop-halted-p)
               (arm-fiq-line *bpmp*)
               (arm-irq-line *bpmp*)
               (arm-mode *bpmp*)
               (arm-cpsr *bpmp*)
               (arm-spsr-of *bpmp*)
               (aref (arm-r *bpmp*) 14)
               (arm-pc *bpmp*))
         (list 0 1 0 +mode-fiq+ #xD1 #x93 (+ +iram-entry+ 4) +iram-fiq+))
  (setq *bpmp-stop* 0)
  (bpmp-run-frame 2)
  (check "bpmp fiq: handler executes R7=0x44"
         (list (aref (arm-r *bpmp*) 7) (arm-pc *bpmp*))
         (list #x44 (+ +iram-fiq+ 4)))

  ;; 7) Clear FIR bit 6 and bpmp-reset restores PC, mode, CPSR, lines, and counters
  (w32 (+ +lic0+ #x1C) #x40)
  (bpmp-reset +iram-entry+)
  (check "bpmp reset: restores PC, SVC mode, CPSR, and clears lines"
         (list (arm-pc *bpmp*)
               (arm-mode *bpmp*)
               (arm-cpsr *bpmp*)
               (arm-fiq-line *bpmp*)
               (arm-irq-line *bpmp*)
               (arm-exc *bpmp*)
               *bpmp-stop*
               *bpmp-insns*)
         (list +iram-entry+ +mode-svc+ #xD3 0 0 0 0 0))
  (check "bpmp irq wake: zero unmapped accesses" *soc-unmapped* 0))

(run-bpmp-irq-wake-tests)
(host-write-string "nx_bpmp_irq_wake: all passed")
(host-newline)
