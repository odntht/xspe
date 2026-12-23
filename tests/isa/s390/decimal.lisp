;;;; decimal.lisp - Tests of the S/370 decimal instructions (AP SP ZAP CP MP DP SRP PACK UNPK MVO MVN MVZ ED EDMK).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Expected values: the examples of [S370POP] (GA22-7000-10) Appendix A,
;;;; A-23 to A-36, where the manual gives them ("manual A-nn" below), and
;;;; otherwise values worked by hand from the rules of chapters 7 and 8
;;;; ("rule 8-nn"). None comes from running the description.

(in-package :isa.s390)

(defun dec-check (label got want)
  (unless (equal got want)
    (error "FAIL ~A: got ~S want ~S" label got want)))

(defun dec-put (addr bytes)
  (let ((a addr))
    (dolist (b bytes)
      (s390-store 8 a b)
      (incf a))))

(defun dec-get (addr n)
  (loop for k from 0 below n collect (s390-load 8 (+ addr k))))

;; code at #x9000, clear of the data of the manual's examples
(defun dec-run370 (cpu forms)
  (s390-write-code #x9000 (s390-assemble (append forms '((svc :i2 0))) #x9000))
  (s370-start cpu #x9000)
  (s370-run cpu 100))

(defun dec-run360 (cpu forms)
  (s390-write-code #x9000 (s390-assemble (append forms '((svc :i2 0))) #x9000))
  (s360-start cpu #x9000)
  (s360-run cpu 100))

(defun dec-cpu (&rest regs)
  "A fresh CPU with the GPRs of the plist REGS (register value ...)."
  (let ((cpu (make-s390)))
    (loop for (r v) on regs by #'cddr do (setf (aref (s390-g cpu) r) v))
    cpu))

;;; ---- ADD DECIMAL: manual A-30 (on S/360 and S/370) -------------------------
(dolist (s360 '(t nil))
  (let ((cpu (dec-cpu 12 #x2000 13 #x500))
        (prog '((ap :l1 2 :l2 3 :b1 12 :d1 0 :b2 13 :d2 0))))
    (dec-put #x2000 '(#x38 #x46 #x0D))
    (dec-put #x500 '(#x01 #x12 #x34 #x5C))
    (if s360 (dec-run360 cpu prog) (dec-run370 cpu prog))
    (dec-check 'ap-a30 (dec-get #x2000 3) '(#x73 #x88 #x5C))
    (dec-check 'ap-a30-cc (s390-cc cpu) 2)
    (dec-check 'ap-a30-op2 (dec-get #x500 4) '(#x01 #x12 #x34 #x5C))
    (dec-check 'ap-a30-exc (s390-exc cpu) +exc-svc+)))

;;; ---- ADD DECIMAL overflow, rule 8-2 and 8-5 --------------------------------
;; 9 + 1 in one digit: 0, plus (the true sum's sign), CC 3; no interruption
;; with the decimal-overflow mask 0, interruption code 10 with it 1
(let ((cpu (dec-cpu 12 #x2100)))
  (dec-put #x2100 '(#x9C))
  (dec-put #x2110 '(#x1C))
  (dec-run370 cpu '((ap :l1 0 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'ap-ovf (dec-get #x2100 1) '(#x0C))
  (dec-check 'ap-ovf-cc (s390-cc cpu) 3)
  (dec-check 'ap-ovf-nomask (s390-exc cpu) +exc-svc+))
(let ((cpu (dec-cpu 12 #x2100)))
  (setf (s390-pm cpu) 4)
  (dec-put #x2100 '(#x9D))
  (dec-put #x2110 '(#x1D))
  (dec-run370 cpu '((ap :l1 0 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  ;; -10: the zero result keeps the minus sign of the true sum
  (dec-check 'ap-ovf-neg (dec-get #x2100 1) '(#x0D))
  (dec-check 'ap-ovf-neg-cc (s390-cc cpu) 3)
  (dec-check 'ap-ovf-trap (s390-exc cpu) +exc-decimal-overflow+))
;; the fixed-point overflow mask alone (8) does not enable decimal overflow
(let ((cpu (dec-cpu 12 #x2100)))
  (setf (s390-pm cpu) 8)
  (dec-put #x2100 '(#x9C))
  (dec-put #x2110 '(#x1C))
  (dec-run370 cpu '((ap :l1 0 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'ap-ovf-pm8 (s390-exc cpu) +exc-svc+))
;; a number added to itself (coincident operands), rule 8-3: 999 + 999 = 1998
(let ((cpu (dec-cpu 12 #x2100)))
  (dec-put #x2100 '(#x00 #x99 #x9C))
  (dec-run370 cpu '((ap :l1 2 :l2 2 :b1 12 :d1 0 :b2 12 :d2 0)))
  (dec-check 'ap-self (dec-get #x2100 3) '(#x01 #x99 #x8C))
  (dec-check 'ap-self-cc (s390-cc cpu) 2))

;;; ---- SUBTRACT DECIMAL, rule 8-11 -------------------------------------------
(let ((cpu (dec-cpu 12 #x2100)))
  (dec-put #x2100 '(#x01 #x0C))   ; +10
  (dec-put #x2110 '(#x3C))        ; +3
  (dec-put #x2120 '(#x1C))        ; +1
  (dec-put #x2130 '(#x3F))        ; +3, alternate plus
  (dec-put #x2140 '(#x00 #x4D))   ; -4
  (dec-put #x2150 '(#x4B))        ; -4, alternate minus
  (dec-run370 cpu '((sp :l1 1 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)       ; 10 - 3 = 7
                    (sp :l1 0 :l2 0 :b1 12 :d1 #x20 :b2 12 :d2 #x30)     ; 1 - 3 = -2
                    (sp :l1 1 :l2 0 :b1 12 :d1 #x40 :b2 12 :d2 #x50)))   ; -4 - -4 = 0
  (dec-check 'sp-pos (dec-get #x2100 2) '(#x00 #x7C))
  (dec-check 'sp-neg (dec-get #x2120 1) '(#x2D))
  (dec-check 'sp-zero (dec-get #x2140 2) '(#x00 #x0C))
  (dec-check 'sp-zero-cc (s390-cc cpu) 0)
  (dec-check 'sp-op2 (dec-get #x2150 1) '(#x4B)))
;; a field subtracted from itself is set to zero (8-3 programming note)
(let ((cpu (dec-cpu 12 #x2100)))
  (dec-put #x2100 '(#x12 #x34 #x5D))
  (dec-run370 cpu '((sp :l1 2 :l2 2 :b1 12 :d1 0 :b2 12 :d2 0)))
  (dec-check 'sp-self (dec-get #x2100 3) '(#x00 #x00 #x0C))
  (dec-check 'sp-self-cc (s390-cc cpu) 0))

;;; ---- ZERO AND ADD: manual A-36, sign codes rule 8-1, 8-12 ------------------
(let ((cpu (dec-cpu 9 #x4000)))
  (dec-put #x4000 '(#x12 #x34 #x56 #x78 #x90))
  (dec-put #x4500 '(#x38 #x46 #x0D))
  (dec-run370 cpu '((zap :l1 4 :l2 2 :b1 9 :d1 0 :b2 9 :d2 #x500)))
  (dec-check 'zap-a36 (dec-get #x4000 5) '(#x00 #x00 #x38 #x46 #x0D))
  (dec-check 'zap-a36-cc (s390-cc cpu) 1))
;; the alternate codes A E F give C, B gives D; a minus zero becomes plus
(let ((cpu (dec-cpu 12 #x2200)))
  (dec-put #x2200 '(#x5A #x5B #x5E #x5F #x0D #x0B))
  (dec-run370 cpu '((zap :l1 0 :l2 0 :b1 12 :d1 #x10 :b2 12 :d2 0)
                    (zap :l1 0 :l2 0 :b1 12 :d1 #x11 :b2 12 :d2 1)
                    (zap :l1 0 :l2 0 :b1 12 :d1 #x12 :b2 12 :d2 2)
                    (zap :l1 0 :l2 0 :b1 12 :d1 #x13 :b2 12 :d2 3)
                    (zap :l1 0 :l2 0 :b1 12 :d1 #x14 :b2 12 :d2 5)
                    (zap :l1 0 :l2 0 :b1 12 :d1 #x15 :b2 12 :d2 4)))
  (dec-check 'zap-signs (dec-get #x2210 6) '(#x5C #x5D #x5C #x5C #x0C #x0C))
  (dec-check 'zap-zero-cc (s390-cc cpu) 0))
;; overflow: 12345 into one byte keeps 5, CC 3
(let ((cpu (dec-cpu 12 #x2200)))
  (dec-put #x2200 '(#x12 #x34 #x5D))
  (dec-run370 cpu '((zap :l1 0 :l2 2 :b1 12 :d1 #x10 :b2 12 :d2 0)))
  (dec-check 'zap-ovf (dec-get #x2210 1) '(#x5D))
  (dec-check 'zap-ovf-cc (s390-cc cpu) 3))
;; overlap with the first operand's rightmost byte to the right (8-12):
;; 3 bytes at 2301 moved into 5 bytes ending one byte further right
(let ((cpu (dec-cpu 12 #x2300)))
  (dec-put #x2300 '(#x77 #x12 #x34 #x5C #x99))
  (dec-run370 cpu '((zap :l1 4 :l2 2 :b1 12 :d1 0 :b2 12 :d2 1)))
  (dec-check 'zap-overlap (dec-get #x2300 5) '(#x00 #x00 #x12 #x34 #x5C)))

;;; ---- data exception, rule 8-2: nothing stored, code 7 ----------------------
(let ((cpu (dec-cpu 12 #x2400)))
  (dec-put #x2400 '(#x12 #x3C))
  (dec-put #x2410 '(#x1A #x2C))   ; digit code A
  (dec-run370 cpu '((ap :l1 1 :l2 1 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'data-digit (s390-exc cpu) +exc-data+)
  (dec-check 'data-digit-mem (dec-get #x2400 2) '(#x12 #x3C)))
(let ((cpu (dec-cpu 12 #x2400)))
  (dec-put #x2400 '(#x12 #x3C))
  (dec-put #x2410 '(#x12 #x34))   ; sign code 4
  (dec-run370 cpu '((ap :l1 1 :l2 1 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'data-sign (s390-exc cpu) +exc-data+)
  (dec-check 'data-sign-mem (dec-get #x2400 2) '(#x12 #x3C)))
;; ZAP does not check its first operand (A-36 note)
(let ((cpu (dec-cpu 12 #x2400)))
  (dec-put #x2400 '(#xAB #xCD))
  (dec-put #x2410 '(#x7C))
  (dec-run370 cpu '((zap :l1 1 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'zap-nocheck (dec-get #x2400 2) '(#x00 #x7C))
  (dec-check 'zap-nocheck-exc (s390-exc cpu) +exc-svc+))
(let ((cpu (dec-cpu 12 #x2400)))
  (dec-put #x2400 '(#x12 #x3C))
  (dec-put #x2410 '(#x12 #x35))
  (dec-run370 cpu '((cp :l1 1 :l2 1 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'cp-data (s390-exc cpu) +exc-data+))

;;; ---- COMPARE DECIMAL: manual A-31, rule 8-5 --------------------------------
(let ((cpu (dec-cpu 12 #x600 13 #x300)))
  (dec-put #x700 '(#x17 #x25 #x35 #x6D))
  (dec-put #x500 '(#x72 #x14 #x2D))
  (dec-run370 cpu '((cp :l1 3 :l2 2 :b1 12 :d1 #x100 :b2 13 :d2 #x200)))
  (dec-check 'cp-a31 (s390-cc cpu) 1))
(let ((cpu (dec-cpu 12 #x2500)))
  (dec-put #x2500 '(#x0D #x0C #x1C #x9D #x5D #x3D #x00 #x4F))
  (dec-run370 cpu '((cp :l1 0 :l2 0 :b1 12 :d1 0 :b2 12 :d2 1)))   ; -0 : +0
  (dec-check 'cp-zeros (s390-cc cpu) 0))
(let ((cpu (dec-cpu 12 #x2500)))
  (dec-run370 cpu '((cp :l1 0 :l2 0 :b1 12 :d1 2 :b2 12 :d2 3)))   ; +1 : -9
  (dec-check 'cp-high (s390-cc cpu) 2))
(let ((cpu (dec-cpu 12 #x2500)))
  (dec-run370 cpu '((cp :l1 0 :l2 0 :b1 12 :d1 4 :b2 12 :d2 5)))   ; -5 : -3
  (dec-check 'cp-neg-low (s390-cc cpu) 1))
(let ((cpu (dec-cpu 12 #x2500)))
  (dec-run370 cpu '((cp :l1 1 :l2 0 :b1 12 :d1 6 :b2 12 :d2 1)))   ; +4 (F) : +0
  (dec-check 'cp-alt-high (s390-cc cpu) 2))

;;; ---- MULTIPLY DECIMAL: manual A-34, rule 8-10 ------------------------------
(let ((cpu (dec-cpu 4 #x1200 6 #x500)))
  (dec-put #x1202 '(#x38 #x46 #x0D))
  (dec-put #x500 '(#x32 #x1D))
  (setf (s390-cc cpu) 3)
  (dec-run370 cpu '((zap :l1 4 :l2 2 :b1 4 :d1 #x100 :b2 4 :d2 2)
                    (mp :l1 4 :l2 1 :b1 4 :d1 #x100 :b2 6 :d2 0)))
  (dec-check 'mp-a34 (dec-get #x1300 5) '(#x01 #x23 #x45 #x66 #x0C))
  ;; ZAP set CC 1 (negative); MP leaves it
  (dec-check 'mp-a34-cc (s390-cc cpu) 1))
;; a zero product takes the algebraic sign
(let ((cpu (dec-cpu 12 #x2600)))
  (dec-put #x2600 '(#x00 #x00 #x0C))
  (dec-put #x2610 '(#x5D))
  (dec-run370 cpu '((mp :l1 2 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'mp-minus-zero (dec-get #x2600 3) '(#x00 #x00 #x0D)))
;; the multiplicand lacks one leftmost zero byte: data exception
(let ((cpu (dec-cpu 12 #x2600)))
  (dec-put #x2600 '(#x01 #x23 #x4C))
  (dec-put #x2610 '(#x2C))
  (dec-run370 cpu '((mp :l1 2 :l2 0 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'mp-zeros-data (s390-exc cpu) +exc-data+)
  (dec-check 'mp-zeros-mem (dec-get #x2600 3) '(#x01 #x23 #x4C)))
;; L2 not less than L1, and L2 above 7: specification exception
(let ((cpu (dec-cpu 12 #x2600)))
  (dec-run370 cpu '((mp :l1 2 :l2 2 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'mp-spec-len (s390-exc cpu) +exc-specification+))
(let ((cpu (dec-cpu 12 #x2600)))
  (dec-run370 cpu '((mp :l1 9 :l2 8 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'mp-spec-8 (s390-exc cpu) +exc-specification+))

;;; ---- DIVIDE DECIMAL: manual A-31, rule 8-5, 8-6 ----------------------------
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-put #x2000 '(#x01 #x23 #x45 #x67 #x8C))
  (dec-put #x3000 '(#x32 #x1D))
  (setf (s390-cc cpu) 3)
  (dec-run370 cpu '((dp :l1 4 :l2 1 :b1 12 :d1 0 :b2 13 :d2 0)))
  (dec-check 'dp-a31 (dec-get #x2000 5) '(#x38 #x46 #x0D #x01 #x8C))
  (dec-check 'dp-a31-cc (s390-cc cpu) 3))
;; A-31 note 3: the one-byte divisor at 3001 gives a quotient too long
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-put #x2000 '(#x01 #x23 #x45 #x67 #x8C))
  (dec-put #x3000 '(#x32 #x1D))
  (dec-run370 cpu '((dp :l1 4 :l2 0 :b1 12 :d1 0 :b2 13 :d2 1)))
  (dec-check 'dp-divide (s390-exc cpu) +exc-decimal-divide+)
  (dec-check 'dp-divide-mem (dec-get #x2000 5) '(#x01 #x23 #x45 #x67 #x8C)))
;; a zero divisor, also zero by zero
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-put #x2000 '(#x00 #x00 #x0C))
  (dec-put #x3000 '(#x0C))
  (dec-run370 cpu '((dp :l1 2 :l2 0 :b1 12 :d1 0 :b2 13 :d2 0)))
  (dec-check 'dp-zero (s390-exc cpu) +exc-decimal-divide+))
;; -7 / +3: quotient -2 (two bytes), remainder -1 (the dividend's sign)
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-put #x2000 '(#x00 #x00 #x7D))
  (dec-put #x3000 '(#x3C))
  (dec-run370 cpu '((dp :l1 2 :l2 0 :b1 12 :d1 0 :b2 13 :d2 0)))
  (dec-check 'dp-signs (dec-get #x2000 3) '(#x00 #x2D #x1D)))
;; +2 / -7: quotient minus zero, remainder +2
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-put #x2000 '(#x00 #x00 #x2C))
  (dec-put #x3000 '(#x7D))
  (dec-run370 cpu '((dp :l1 2 :l2 0 :b1 12 :d1 0 :b2 13 :d2 0)))
  (dec-check 'dp-zero-q (dec-get #x2000 3) '(#x00 #x0D #x2C)))
(let ((cpu (dec-cpu 12 #x2000 13 #x3000)))
  (dec-run370 cpu '((dp :l1 1 :l2 1 :b1 12 :d1 0 :b2 13 :d2 0)))
  (dec-check 'dp-spec (s390-exc cpu) +exc-specification+))

;;; ---- SHIFT AND ROUND DECIMAL: manual A-35, rule 8-10, 8-11 -----------------
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2700 '(#x00 #x01 #x23 #x45 #x67 #x8C))
  (dec-run370 cpu '((srp :l1 5 :m2 0 :b1 12 :d1 0 :b2 0 :d2 3)))
  (dec-check 'srp-left (dec-get #x2700 6) '(#x12 #x34 #x56 #x78 #x00 #x0C))
  (dec-check 'srp-left-cc (s390-cc cpu) 2))
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2710 '(#x01 #x23 #x45 #x67 #x8C))
  (dec-run370 cpu '((srp :l1 4 :m2 0 :b1 12 :d1 #x10 :b2 0 :d2 63)))
  (dec-check 'srp-right (dec-get #x2710 5) '(#x00 #x12 #x34 #x56 #x7C))
  (dec-check 'srp-right-cc (s390-cc cpu) 2))
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2720 '(#x12 #x39 #x60 #x0D))
  (dec-run370 cpu '((srp :l1 3 :m2 5 :b1 12 :d1 #x20 :b2 0 :d2 61)))
  (dec-check 'srp-round (dec-get #x2720 4) '(#x00 #x01 #x24 #x0D))
  (dec-check 'srp-round-cc (s390-cc cpu) 1))
;; a nonzero digit shifted out to the left: overflow, CC 3, code 10 with the mask
(let ((cpu (dec-cpu 12 #x2700)))
  (setf (s390-pm cpu) 4)
  (dec-put #x2730 '(#x12 #x34 #x5C))
  (dec-run370 cpu '((srp :l1 2 :m2 0 :b1 12 :d1 #x30 :b2 0 :d2 1)))
  (dec-check 'srp-ovf (dec-get #x2730 3) '(#x23 #x45 #x0C))
  (dec-check 'srp-ovf-cc (s390-cc cpu) 3)
  (dec-check 'srp-ovf-trap (s390-exc cpu) +exc-decimal-overflow+))
;; all digits shifted out: zero with the original sign, preferred code
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2740 '(#x98 #x7B))
  (dec-run370 cpu '((srp :l1 1 :m2 0 :b1 12 :d1 #x40 :b2 0 :d2 3)))
  (dec-check 'srp-ovf-all (dec-get #x2740 2) '(#x00 #x0D))
  (dec-check 'srp-ovf-all-cc (s390-cc cpu) 3)
  (dec-check 'srp-ovf-all-exc (s390-exc cpu) +exc-svc+))
;; 32 digits right (100000) with rounding 5: zero, plus
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2750 '(#x99 #x99 #x9D))
  (dec-run370 cpu '((srp :l1 2 :m2 5 :b1 12 :d1 #x50 :b2 0 :d2 32)))
  (dec-check 'srp-right32 (dec-get #x2750 3) '(#x00 #x00 #x0C))
  (dec-check 'srp-right32-cc (s390-cc cpu) 0))
;; the shift count from B2: R5 = -2, so 12345 right 2 rounded is 123
(let ((cpu (dec-cpu 12 #x2700 5 #xFFFFFFFE)))
  (dec-put #x2760 '(#x12 #x34 #x5C))
  (dec-run370 cpu '((srp :l1 2 :m2 5 :b1 12 :d1 #x60 :b2 5 :d2 0)))
  (dec-check 'srp-b2 (dec-get #x2760 3) '(#x00 #x12 #x3C)))
;; no shift: sign F becomes C; a minus zero after a right shift becomes plus
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2770 '(#x12 #x3F #x00 #x4D))
  (dec-run370 cpu '((srp :l1 1 :m2 0 :b1 12 :d1 #x70 :b2 0 :d2 0)
                    (srp :l1 1 :m2 0 :b1 12 :d1 #x72 :b2 0 :d2 63)))
  (dec-check 'srp-noshift (dec-get #x2770 2) '(#x12 #x3C))
  (dec-check 'srp-minus-zero (dec-get #x2772 2) '(#x00 #x0C))
  (dec-check 'srp-minus-zero-cc (s390-cc cpu) 0))
;; a rounding digit that is not a digit code: data exception, nothing stored
(let ((cpu (dec-cpu 12 #x2700)))
  (dec-put #x2780 '(#x12 #x3C))
  (dec-run370 cpu '((srp :l1 1 :m2 10 :b1 12 :d1 #x80 :b2 0 :d2 0)))
  (dec-check 'srp-data (s390-exc cpu) +exc-data+)
  (dec-check 'srp-data-mem (dec-get #x2780 2) '(#x12 #x3C)))

;;; ---- PACK, UNPK, MVO, MVN, MVZ: manual A-23 to A-30 ------------------------
;; A-25: PACK in place. The OCR of the zoned input is lost; F1 F2 F3 C4 is
;; the input that the packed result 00 01 23 4C needs by rule 7-30.
(let ((cpu (dec-cpu 12 #x1000)))
  (dec-put #x1000 '(#xF1 #xF2 #xF3 #xC4))
  (dec-run370 cpu '((pack :l1 3 :l2 3 :b1 12 :d1 0 :b2 12 :d2 0)))
  (dec-check 'pack-a25 (dec-get #x1000 4) '(#x00 #x01 #x23 #x4C)))
;; rule 7-30: the first operand too short drops the leftmost digits; no checks
(let ((cpu (dec-cpu 12 #x2800)))
  (dec-put #x2800 '(#xF1 #xF2 #xF3 #xF4 #xA5))
  (dec-run370 cpu '((pack :l1 1 :l2 4 :b1 12 :d1 #x10 :b2 12 :d2 0)))
  (dec-check 'pack-short (dec-get #x2810 2) '(#x34 #x5A)))
(let ((cpu (dec-cpu 12 #x1000 13 #x2500)))
  (dec-put #x2501 '(#x12 #x3D))
  (dec-run370 cpu '((unpk :l1 4 :l2 1 :b1 12 :d1 0 :b2 13 :d2 1)))
  (dec-check 'unpk-a30 (dec-get #x1000 5) '(#xF0 #xF0 #xF1 #xF2 #xD3)))
(let ((cpu (dec-cpu 12 #x5600 15 #x4500)))
  (dec-put #x5600 '(#x77 #x88 #x99 #x0C))
  (dec-put #x4500 '(#x12 #x34 #x56))
  (dec-run370 cpu '((mvo :l1 3 :l2 2 :b1 12 :d1 0 :b2 15 :d2 0)))
  (dec-check 'mvo-a23 (dec-get #x5600 4) '(#x01 #x23 #x45 #x6C)))
(let ((cpu (dec-cpu 14 #x7090 15 #x7040)))
  (dec-put #x7090 '(#xC6 #xC7 #xC8 #xC9))
  (dec-put #x7041 '(#xF0 #xF1 #xF2 #xF3 #xF4 #xF5))
  (dec-run370 cpu '((mvn :l 3 :b1 15 :d1 1 :b2 14 :d2 0)))
  (dec-check 'mvn-a23 (dec-get #x7041 6) '(#xF6 #xF7 #xF8 #xF9 #xF4 #xF5))
  (dec-check 'mvn-a23-src (dec-get #x7090 4) '(#xC6 #xC7 #xC8 #xC9)))
(let ((cpu (dec-cpu 15 #x800)))
  (dec-put #x800 '(#xF1 #xC2 #xF3 #xC4 #xF5 #xC6))
  (dec-run370 cpu '((mvz :l 4 :b1 15 :d1 1 :b2 15 :d2 0)))
  (dec-check 'mvz-a24 (dec-get #x800 6) '(#xF1 #xF2 #xF3 #xF4 #xF5 #xF6)))

;;; ---- EDIT: manual A-32, A-33 -----------------------------------------------
(defparameter *dec-pattern* '(#x40 #x20 #x20 #x6B #x20 #x21 #x20 #x4B #x20 #x20 #x40 #xC3 #xD9))
(let ((cpu (dec-cpu 12 #x1000)))
  (dec-put #x1000 *dec-pattern*)
  (dec-put #x1200 '(#x02 #x57 #x42 #x6C))
  (dec-run370 cpu '((ed :l 12 :b1 12 :d1 0 :b2 12 :d2 #x200)))
  (dec-check 'ed-a32 (dec-get #x1000 13)
             '(#x40 #x40 #xF2 #x6B #xF5 #xF7 #xF4 #x4B #xF2 #xF6 #x40 #x40 #x40))
  (dec-check 'ed-a32-cc (s390-cc cpu) 2)
  (dec-check 'ed-a32-src (dec-get #x1200 4) '(#x02 #x57 #x42 #x6C)))
(let ((cpu (dec-cpu 12 #x1000)))
  (dec-put #x1000 *dec-pattern*)
  (dec-put #x1200 '(#x00 #x00 #x02 #x6D))
  (dec-run370 cpu '((ed :l 12 :b1 12 :d1 0 :b2 12 :d2 #x200)))
  (dec-check 'ed-a33 (dec-get #x1000 13)
             '(#x40 #x40 #x40 #x40 #x40 #x40 #xF0 #x4B #xF2 #xF6 #x40 #xC3 #xD9))
  (dec-check 'ed-a33-cc (s390-cc cpu) 1))
;; rule 8-7: a field separator becomes the fill byte and turns the
;; indicator off; the last field (after it) has no digits, so CC 0
(let ((cpu (dec-cpu 12 #x2900)))
  (dec-put #x2900 '(#x5C #x20 #x20 #x22 #xC1))
  (dec-put #x2910 '(#x12))
  (dec-run370 cpu '((ed :l 4 :b1 12 :d1 0 :b2 12 :d2 #x10)))
  (dec-check 'ed-fs (dec-get #x2900 5) '(#x5C #xF1 #xF2 #x5C #x5C))
  (dec-check 'ed-fs-cc (s390-cc cpu) 0))
;; rule 8-8: a significance starter with a zero digit gives the fill byte
;; and turns the indicator on; the plus sign turns it off; CC 0 (zero field)
(let ((cpu (dec-cpu 12 #x2900)))
  (dec-put #x2920 '(#x40 #x21 #x20 #x20))
  (dec-put #x2930 '(#x00 #x0C))
  (dec-run370 cpu '((ed :l 3 :b1 12 :d1 #x20 :b2 12 :d2 #x30)))
  (dec-check 'ed-ss (dec-get #x2920 4) '(#x40 #x40 #xF0 #xF0))
  (dec-check 'ed-ss-cc (s390-cc cpu) 0))
;; rule 8-7: a sign code in a source byte's left four bits is a data exception
(let ((cpu (dec-cpu 12 #x2900)))
  (dec-put #x2940 '(#x40 #x20 #x20))
  (dec-put #x2950 '(#xA1))
  (dec-run370 cpu '((ed :l 2 :b1 12 :d1 #x40 :b2 12 :d2 #x50)))
  (dec-check 'ed-data (s390-exc cpu) +exc-data+))

;;; ---- EDIT AND MARK: manual A-33, A-34; GR1 rule 8-9 ------------------------
(let ((cpu (dec-cpu 12 #x1000)))
  (dec-put #x1000 *dec-pattern*)
  (dec-put #x1200 '(#x02 #x57 #x42 #x6C))
  (dec-run370 cpu '((la :r1 1 :x2 0 :b1 12 :d1 6)
                    (edmk :l 12 :b1 12 :d1 0 :b2 12 :d2 #x200)
                    (bctr :r1 1 :r2 0)
                    (mvi :i2 #x5B :b1 1 :d1 0)))
  (dec-check 'edmk-a34 (dec-get #x1000 13)
             '(#x40 #x5B #xF2 #x6B #xF5 #xF7 #xF4 #x4B #xF2 #xF6 #x40 #x40 #x40))
  (dec-check 'edmk-a34-gr1 (aref (s390-g cpu) 1) #x1001)
  (dec-check 'edmk-a34-cc (s390-cc cpu) 2))
(let ((cpu (dec-cpu 12 #x1000)))
  (dec-put #x1000 *dec-pattern*)
  (dec-put #x1200 '(#x00 #x00 #x02 #x6D))
  (dec-run370 cpu '((la :r1 1 :x2 0 :b1 12 :d1 6)
                    (edmk :l 12 :b1 12 :d1 0 :b2 12 :d2 #x200)
                    (bctr :r1 1 :r2 0)
                    (mvi :i2 #x5B :b1 1 :d1 0)))
  (dec-check 'edmk-a34-neg (dec-get #x1000 13)
             '(#x40 #x40 #x40 #x40 #x40 #x5B #xF0 #x4B #xF2 #xF6 #x40 #xC3 #xD9))
  (dec-check 'edmk-a34-neg-gr1 (aref (s390-g cpu) 1) #x1005)
  (dec-check 'edmk-a34-neg-cc (s390-cc cpu) 1))
;; 24-bit mode: bits 8-31 of GR1 get the address, bits 0-7 stay
(let ((cpu (dec-cpu 12 #x1000 1 #xAB000000)))
  (dec-put #x1000 *dec-pattern*)
  (dec-put #x1200 '(#x02 #x57 #x42 #x6C))
  (dec-run370 cpu '((edmk :l 12 :b1 12 :d1 0 :b2 12 :d2 #x200)))
  (dec-check 'edmk-gr1-hi (aref (s390-g cpu) 1) #xAB001002))
;; no digit made significant while the indicator was off: GR1 unchanged
(let ((cpu (dec-cpu 12 #x2900 1 #x12345678)))
  (dec-put #x2920 '(#x40 #x21 #x20 #x20))
  (dec-put #x2930 '(#x00 #x0C))
  (dec-run370 cpu '((edmk :l 3 :b1 12 :d1 #x20 :b2 12 :d2 #x30)))
  (dec-check 'edmk-nomark (aref (s390-g cpu) 1) #x12345678))

(format t "PASS s390_decimal~%")
