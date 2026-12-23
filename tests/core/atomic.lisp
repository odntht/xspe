;;;; atomic.lisp - DEFINSN :atomic facts and derived atomic-strategy across A64, RV64G and PPC64 (src/core/atomic.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :core)

(defun fmt-strat (st)
  (cond
    ((null st) "none")
    ((member (getf st :kind) '(:direct :direct-clr))
     (format nil "~(~A ~A~@[ ~S~]~@[ fence=~A~]~)"
             (getf st :kind) (insn-name (getf st :insn)) (getf st :fields) (getf st :fence)))
    (t
     (format nil "~(~A ~D ~A~@[ ~S~]/~A~@[ ~S~]~@[ fence=~A~]~)"
             (getf st :kind) (getf st :width)
             (insn-name (getf st :ll)) (getf st :ll-fields)
             (insn-name (getf st :sc)) (getf st :sc-fields)
             (getf st :fence)))))

(defun show-matrix (label isa features ops widths &optional (order :seq-cst))
  (format t "~A (~(~A~)):~%" label order)
  (dolist (op ops)
    (format t "  ~(~A~):~{ ~D=~A~}~%" op
            (loop for w in widths
                  collect w
                  collect (fmt-strat (atomic-strategy isa :op op :width w :order order :features features))))))

;; 1. A64 ARMv8.0 (no :lse, no :lse2): LL/SC for RMW/CAS and 128-bit load/store; LDAR/STLR for acquire/release
(show-matrix "a64-v8.0" 'isa.a64::a64 '() '(:load :store :cas :add :and :or :xor :swap) '(8 16 32 64 128))
(show-matrix "a64-v8.0" 'isa.a64::a64 '() '(:load :store) '(8 16 32 64) :acquire)
(show-matrix "a64-v8.0" 'isa.a64::a64 '() '(:load :store) '(8 16 32 64) :release)

;; 2. A64 ARMv8.1 (:lse, active a78c model): single-instruction CASAL/LDADDAL/LDCLRAL/LDSETAL/LDEORAL/SWPAL/CASPAL
(show-matrix "a64-lse" 'isa.a64::a64 :model '(:load :store :cas :add :and :or :xor :swap :smax :umin) '(8 16 32 64 128))

;; 3. A64 ARMv8.4 (:lse :lse2): 128-bit aligned load/store becomes direct LDP/STP; unaligned 128-bit refused
(show-matrix "a64-lse2" 'isa.a64::a64 '(:lse :lse2) '(:load :store :cas) '(64 128))
(format t "a64-lse2 unaligned-128 load: ~A~%"
        (fmt-strat (atomic-strategy 'isa.a64::a64 :op :load :width 128 :align 8 :order :relaxed :features '(:lse :lse2))))

;; 4. RV64G (:a): direct RCsc AMOs at 32/64, LR/SC for 32/64 CAS, subword 32-bit LR/SC for 8/16
(show-matrix "rv64g" 'isa.rv64::rv64 :model '(:load :store :cas :add :and :or :xor :swap :smax :umin) '(8 16 32 64))
(show-matrix "rv64i" 'isa.rv64::rv64 '(:i) '(:load :store :add) '(32 64) :relaxed)

;; 5. PPC64: single-copy plain loads/stores + fence, 32/64 lwarx/stwcx. & ldarx/stdcx., 8/16 subword 32-bit LL/SC
(show-matrix "ppc64" 'isa.ppc::ppu :model '(:load :store :cas :add :swap) '(8 16 32 64))

;; 6. Custom cost-fn overrides default ordering (e.g. preferring CASP-32 over CAS-64 when scored cheaper)
(let* ((pref (choose-atomic-insn 'isa.a64::a64 :op :cas :width 64 :order :seq-cst :features '(:lse)
                                 :cost-fn (lambda (insn spec)
                                            (declare (ignore spec))
                                            (if (eq (insn-name insn) 'isa.a64::casp-32) 1 10)))))
  (unless (and pref (eq (insn-name pref) 'isa.a64::casp-32))
    (error "cost-fn override failed: got ~S" (and pref (insn-name pref))))
  (format t "cost-fn override 64-bit cas: ~(~A~)~%" (insn-name pref)))

;; 7. Verify every declared :atomic fact carries a :ref citation
(let ((missing 0) (total 0))
  (dolist (isa '(isa.a64::a64 isa.rv64::rv64 isa.ppc::ppu))
    (dolist (insn (isa-insn-list isa))
      (let ((spec (insn-atomic insn)))
        (when spec
          (incf total)
          (unless (stringp (getf spec :ref))
            (incf missing)
            (format t "missing :ref on ~S~%" (insn-name insn)))))))
  (unless (= missing 0) (error "~D :atomic facts lack :ref" missing))
  (format t "cited :atomic facts across A64/RV64/PPC: ~D (~D missing :ref)~%" total missing))
