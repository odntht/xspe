;;;; hfp.lisp - Concrete tests of the S/370 hexadecimal floating-point instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each expected value is worked by hand from the rules of [S370POP]
;;;; chapter 9 (the page is given with each group), not from the code:
;;;; 1.0 = X'41100000', 0.5 = X'40800000', 2.0 = X'41200000', 3.0 =
;;;; X'41300000'. A short number is the left half of an FPR; the right half
;;;; is kept. PM 2 is the exponent-underflow mask, PM 1 the significance mask.

(in-package :isa.s390)

(defun hcheck (label got want)
  (unless (equal got want)
    (error "FAIL ~A: got ~X want ~X" label got want)))

;; Run FORMS at #x1000 on MODEL with FPRS ((n value) ...), the 32-bit words
;; MEM ((address value) ...) and the 64-bit words MEM64, then an SVC 0.
(defun hrun (fprs forms &key (pm 0) (model :s370) (mem nil) (mem64 nil))
  (let ((cpu (make-s390)))
    (dolist (p fprs) (setf (aref (s390-f cpu) (first p)) (second p)))
    (dolist (p mem) (s390-store 32 (first p) (second p)))
    (dolist (p mem64) (s390-store 64 (first p) (second p)))
    (setf (s390-pm cpu) pm)
    (s390-write-code #x1000 (s390-assemble (append forms '((svc :i2 0))) #x1000))
    (cond ((eq model :s370) (s370-start cpu #x1000) (s370-run cpu 100))
          ((eq model :esa390) (esa390-start cpu #x1000) (esa390-run cpu 100))
          ((eq model :zarch) (zarch-start cpu #x1000) (zarch-run cpu 100))
          (t (error "no model ~S" model)))
    cpu))

(defun fr (cpu n) (aref (s390-f cpu) n))

;; The run ended at the SVC: no program interruption
(defun hok (label cpu) (hcheck label (s390-exc cpu) +exc-svc+))

;;; ---- ADD NORMALIZED, SUBTRACT NORMALIZED [S370POP] 9-6, 9-14 ----

;; 1.0 + 0.5 = 1.5 (X'41180000'); the right half of F0 is kept
(let ((cpu (hrun '((0 #x4110000012345678) (2 #x4080000000000000)) '((aer :r1 0 :r2 2)))))
  (hcheck 'aer-sum (fr cpu 0) #x4118000012345678)
  (hcheck 'aer-cc (s390-cc cpu) 2)
  (hok 'aer-exc cpu))

;; 1.0 - 1.0 with the significance mask zero: a true zero, CC 0
(let ((cpu (hrun '((0 #x41100000AAAAAAAA) (2 #x4110000000000000)) '((ser :r1 0 :r2 2)))))
  (hcheck 'ser-zero (fr cpu 0) #x00000000AAAAAAAA)
  (hcheck 'ser-zero-cc (s390-cc cpu) 0)
  (hok 'ser-zero-exc cpu))

;; the same with the significance mask one: the characteristic is kept, the
;; sign plus, and a significance interruption (X'0E') [S370POP] 9-7, 6-25
(let ((cpu (hrun '((0 #x41100000AAAAAAAA) (2 #x4110000000000000)) '((ser :r1 0 :r2 2)) :pm 1)))
  (hcheck 'ser-signif (fr cpu 0) #x41000000AAAAAAAA)
  (hcheck 'ser-signif-cc (s390-cc cpu) 0)
  (hcheck 'ser-signif-exc (s390-exc cpu) +exc-significance+))

;; The guard digit: 1.0 - X'40FFFFFF' (1 - 16^-6). The aligned subtrahend
;; keeps its last digit F as the guard digit, so the difference is 16^-6
;; exactly: X'0000001' normalized by six digits, characteristic X'41' - 6
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x40FFFFFF00000000)) '((ser :r1 0 :r2 2)))))
  (hcheck 'ser-guard (fr cpu 0) #x3B10000000000000)
  (hcheck 'ser-guard-cc (s390-cc cpu) 2)
  (hok 'ser-guard-exc cpu))

;; Exponent overflow: X'7FF00000' + X'7FF00000' carries, the characteristic
;; 128 wraps to 0, the fraction X'1E0000' is correct, X'0C' [S370POP] 9-6
(let ((cpu (hrun '((0 #x7FF0000000000000) (2 #x7FF0000000000000)) '((aer :r1 0 :r2 2)))))
  (hcheck 'aer-ovf (fr cpu 0) #x001E000000000000)
  (hcheck 'aer-ovf-cc (s390-cc cpu) 2)
  (hcheck 'aer-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))

;; Exponent underflow: X'00110000' - X'00100000' = X'0010000' normalized one
;; digit, characteristic -1. Mask zero: a true zero, no interruption
(let ((cpu (hrun '((0 #x0011000000000000) (2 #x0010000000000000)) '((ser :r1 0 :r2 2)))))
  (hcheck 'ser-unf0 (fr cpu 0) 0)
  (hcheck 'ser-unf0-cc (s390-cc cpu) 0)
  (hok 'ser-unf0-exc cpu))
;; mask one: the characteristic is 128 too large (X'7F'), X'0D'
(let ((cpu (hrun '((0 #x0011000000000000) (2 #x0010000000000000)) '((ser :r1 0 :r2 2)) :pm 2)))
  (hcheck 'ser-unf1 (fr cpu 0) #x7F10000000000000)
  (hcheck 'ser-unf1-cc (s390-cc cpu) 2)
  (hcheck 'ser-unf1-exc (s390-exc cpu) +exc-exponent-underflow+))

;; Long and storage forms: 1.0 + 1.0 = 2.0; 2.0 - 1.0 = 1.0; short 0.5 + 0.5 = 1.0
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4120000000000000) (4 #x4080000000000000))
                 '((ad :r1 0 :x2 0 :b1 0 :d1 #x800)
                   (sd :r1 2 :x2 0 :b1 0 :d1 #x800)
                   (ae :r1 4 :x2 0 :b1 0 :d1 #x808))
                 :mem64 '((#x800 #x4110000000000000)) :mem '((#x808 #x40800000)))))
  (hcheck 'ad (fr cpu 0) #x4120000000000000)
  (hcheck 'sd (fr cpu 2) #x4110000000000000)
  (hcheck 'ae (fr cpu 4) #x4110000000000000)
  (hok 'ad-exc cpu))

;; ADR with a negative sum: 1.0 - 3.0 = -2.0, CC 1
(let ((cpu (hrun '((0 #x4110000000000000) (2 #xC130000000000000)) '((adr :r1 0 :r2 2)))))
  (hcheck 'adr-neg (fr cpu 0) #xC120000000000000)
  (hcheck 'adr-neg-cc (s390-cc cpu) 1))

;;; ---- ADD UNNORMALIZED, SUBTRACT UNNORMALIZED [S370POP] 9-7, 9-15 ----

;; X'43000100' + X'41100000': the second fraction shifts two digits, the sum
;; X'001100' keeps its leading zeros; AER of the same operands normalizes it
(let ((cpu (hrun '((0 #x4300010000000000) (2 #x4110000000000000) (4 #x4300010000000000))
                 '((aur :r1 0 :r2 2) (aer :r1 4 :r2 2)))))
  (hcheck 'aur (fr cpu 0) #x4300110000000000)
  (hcheck 'aer-same (fr cpu 4) #x4111000000000000)
  (hcheck 'aur-cc (s390-cc cpu) 2))

;; SUR 1.0 - X'40FFFFFF': the difference X'0000001' is all guard digit; the
;; zero test of an unnormalized result leaves out the guard digit, so the
;; fraction is zero. Mask zero: a true zero, CC 0
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x40FFFFFF00000000)) '((sur :r1 0 :r2 2)))))
  (hcheck 'sur-zero (fr cpu 0) 0)
  (hcheck 'sur-zero-cc (s390-cc cpu) 0)
  (hok 'sur-zero-exc cpu))
;; mask one: the characteristic stays X'41', X'0E'
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x40FFFFFF00000000)) '((sur :r1 0 :r2 2)) :pm 1)))
  (hcheck 'sur-signif (fr cpu 0) #x4100000000000000)
  (hcheck 'sur-signif-exc (s390-exc cpu) +exc-significance+))

;; AWR X'4400000000000000' + 1.0: the fraction shifts three digits
(let ((cpu (hrun '((0 #x4400000000000000) (2 #x4110000000000000)) '((awr :r1 0 :r2 2)))))
  (hcheck 'awr (fr cpu 0) #x4400010000000000)
  (hcheck 'awr-cc (s390-cc cpu) 2))

;; AU, SW from storage: X'41100000' + X'41100000' = X'41200000';
;; 2.0 - 1.0 unnormalized = X'4110000000000000'
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4120000000000000))
                 '((au :r1 0 :x2 0 :b1 0 :d1 #x800) (sw :r1 2 :x2 0 :b1 0 :d1 #x808))
                 :mem '((#x800 #x41100000)) :mem64 '((#x808 #x4110000000000000)))))
  (hcheck 'au (fr cpu 0) #x4120000000000000)
  (hcheck 'sw (fr cpu 2) #x4110000000000000))

;; AUR overflow: X'7FF0...' + X'7FF0...' carries to characteristic 128,
;; which wraps to 0, X'0C'
(let ((cpu (hrun '((0 #x7FF0000000000000) (2 #x7FF0000000000000)) '((aur :r1 0 :r2 2)))))
  (hcheck 'aur-ovf (fr cpu 0) #x001E000000000000)
  (hcheck 'aur-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))

;;; ---- COMPARE [S370POP] 9-8 ----

;; 1.0 against X'40FFFFFF': not equal through the guard digit, first high
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x40FFFFFF00000000)) '((cer :r1 0 :r2 2)))))
  (hcheck 'cer-guard (s390-cc cpu) 2)
  (hcheck 'cer-unchanged (fr cpu 0) #x4110000000000000))
;; 1.0 against the unnormalized 1.0 X'42010000': equal
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4201000000000000)) '((cer :r1 0 :r2 2)))))
  (hcheck 'cer-equal (s390-cc cpu) 0))
;; zero fractions compare equal whatever the sign and characteristic
(let ((cpu (hrun '((0 #x8000000000000000) (2 #x4100000000000000)) '((cer :r1 0 :r2 2)))))
  (hcheck 'cer-zeros (s390-cc cpu) 0))
;; -1.0 against 1.0: first low
(let ((cpu (hrun '((0 #xC110000000000000) (2 #x4110000000000000)) '((cdr :r1 0 :r2 2)))))
  (hcheck 'cdr-low (s390-cc cpu) 1))
;; storage forms: 0.5 against 1.0 (first low), 2.0 against 1.0 (first high)
(let ((cpu (hrun '((0 #x4080000000000000)) '((ce :r1 0 :x2 0 :b1 0 :d1 #x800))
                 :mem '((#x800 #x41100000)))))
  (hcheck 'ce-low (s390-cc cpu) 1))
(let ((cpu (hrun '((0 #x4120000000000000)) '((cd :r1 0 :x2 0 :b1 0 :d1 #x800))
                 :mem64 '((#x800 #x4110000000000000)))))
  (hcheck 'cd-high (s390-cc cpu) 2))

;;; ---- MULTIPLY [S370POP] 9-13 ----

;; MER 1.5 x 2.0: X'180000' x X'200000' = X'030000000000', one leading zero
;; digit, so one left shift: the long product 3.0, the whole of F0 replaced
(let ((cpu (hrun '((0 #x41180000FFFFFFFF) (2 #x4120000000000000)) '((mder :r1 0 :r2 2)))))
  (hcheck 'mer (fr cpu 0) #x4130000000000000)
  (hok 'mer-exc cpu))
;; ME from storage: 2.0 x 2.0 = 4.0
(let ((cpu (hrun '((0 #x4120000000000000)) '((mde :r1 0 :x2 0 :b1 0 :d1 #x800))
                 :mem '((#x800 #x41200000)))))
  (hcheck 'me (fr cpu 0) #x4140000000000000))
;; MER of an unnormalized operand: X'42010000' is normalized to 1.0 first
(let ((cpu (hrun '((0 #x4201000000000000) (2 #x4110000000000000)) '((mder :r1 0 :r2 2)))))
  (hcheck 'mer-unnorm (fr cpu 0) #x4110000000000000))
;; MDR (1 + 16^-13)^2 = 1 + 2x16^-13 + 16^-26: the product fraction is
;; truncated to 14 digits
(let ((cpu (hrun '((0 #x4110000000000001) (2 #x4110000000000001)) '((mdr :r1 0 :r2 2)))))
  (hcheck 'mdr-trunc (fr cpu 0) #x4110000000000002))
;; MD from storage: -1.5 x 2.0 = -3.0
(let ((cpu (hrun '((0 #xC118000000000000)) '((md :r1 0 :x2 0 :b1 0 :d1 #x800))
                 :mem64 '((#x800 #x4120000000000000)))))
  (hcheck 'md-neg (fr cpu 0) #xC130000000000000))
;; Characteristic 128 brought back by normalization: no exponent overflow
;; (X'7F' + X'41' - X'40' = X'80', the product X'02...' shifts left once)
(let ((cpu (hrun '((0 #x7F10000000000000) (2 #x4120000000000000)) '((mdr :r1 0 :r2 2)))))
  (hcheck 'mdr-edge (fr cpu 0) #x7F20000000000000)
  (hok 'mdr-edge-exc cpu))
;; X'7F8...' x 2.0: the product X'10...' needs no shift, characteristic 128:
;; it wraps to 0, X'0C'
(let ((cpu (hrun '((0 #x7F80000000000000) (2 #x4120000000000000)) '((mdr :r1 0 :r2 2)))))
  (hcheck 'mdr-ovf (fr cpu 0) #x0010000000000000)
  (hcheck 'mdr-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))
;; MER underflow: X'20100000' squared, characteristic X'20' + X'20' - X'40'
;; - 1 = -1. Mask zero: a true zero; mask one: X'7F', X'0D'
(let ((cpu (hrun '((0 #x2010000000000000) (2 #x2010000000000000)) '((mder :r1 0 :r2 2)))))
  (hcheck 'mer-unf0 (fr cpu 0) 0)
  (hok 'mer-unf0-exc cpu))
(let ((cpu (hrun '((0 #x2010000000000000) (2 #x2010000000000000)) '((mder :r1 0 :r2 2)) :pm 2)))
  (hcheck 'mer-unf1 (fr cpu 0) #x7F10000000000000)
  (hcheck 'mer-unf1-exc (s390-exc cpu) +exc-exponent-underflow+))
;; A zero operand fraction: a true zero with a plus sign
(let ((cpu (hrun '((0 #xC110000000000000) (2 #x4500000000000000)) '((mdr :r1 0 :r2 2)))))
  (hcheck 'mdr-zero (fr cpu 0) 0))

;;; ---- DIVIDE [S370POP] 9-9 ----

;; 1.0 / 2.0 = 0.5; 3.0 / 1.0 = 3.0 (the quotient fraction is 1 or more:
;; one right shift, characteristic + 1); 1.0 / 3.0 = X'40555555' truncated
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4120000000000000)
                   (4 #x4130000000000000) (6 #x4110000000000000))
                 '((der :r1 0 :r2 2) (der :r1 4 :r2 6) (de :r1 6 :x2 0 :b1 0 :d1 #x800))
                 :mem '((#x800 #x41300000)))))
  (hcheck 'der-half (fr cpu 0) #x4080000000000000)
  (hcheck 'der-three (fr cpu 4) #x4130000000000000)
  (hcheck 'de-third (fr cpu 6) #x4055555500000000)
  (hok 'der-exc cpu))
;; DDR 1.0 / 3.0: floor(2^56 / 3) = X'55555555555555'; DD -2.0 / 1.0 = -2.0
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4130000000000000) (4 #xC120000000000000))
                 '((ddr :r1 0 :r2 2) (dd :r1 4 :x2 0 :b1 0 :d1 #x800))
                 :mem64 '((#x800 #x4110000000000000)))))
  (hcheck 'ddr-third (fr cpu 0) #x4055555555555555)
  (hcheck 'dd-neg (fr cpu 4) #xC120000000000000))
;; A zero divisor fraction: floating-point divide (X'0F'), suppressed
(let ((cpu (hrun '((0 #x4110000012345678) (2 #x4100000000000000)) '((der :r1 0 :r2 2)))))
  (hcheck 'der-div0 (s390-exc cpu) +exc-fp-divide+)
  (hcheck 'der-div0-kept (fr cpu 0) #x4110000012345678))
;; A zero dividend fraction, minus sign: a true zero, plus
(let ((cpu (hrun '((0 #x8000000000000000) (2 #x4120000000000000)) '((ddr :r1 0 :r2 2)))))
  (hcheck 'ddr-zero (fr cpu 0) 0)
  (hok 'ddr-zero-exc cpu))
;; Overflow: X'7F100000' / X'40100000', equal fractions, characteristic
;; X'7F' - X'40' + X'40' + 1 = 128: X'00100000', X'0C'
(let ((cpu (hrun '((0 #x7F10000000000000) (2 #x4010000000000000)) '((der :r1 0 :r2 2)))))
  (hcheck 'der-ovf (fr cpu 0) #x0010000000000000)
  (hcheck 'der-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))

;;; ---- HALVE [S370POP] 9-10 ----

;; 1.0 / 2 = 0.5; -2.0 / 2 = -1.0; HDR 1.0 / 2 = 0.5
(let ((cpu (hrun '((2 #x4110000000000000) (4 #xC120000000000000) (6 #x4110000000000000))
                 '((her :r1 0 :r2 2) (her :r1 4 :r2 4) (hdr :r1 6 :r2 6)))))
  (hcheck 'her (fr cpu 0) #x4080000000000000)
  (hcheck 'her-neg (fr cpu 4) #xC110000000000000)
  (hcheck 'hdr (fr cpu 6) #x4080000000000000))
;; The last fraction bit goes into the guard digit and does not vanish:
;; X'41000001' / 2 = X'3B800000' (note 3 of 9-10)
(let ((cpu (hrun '((2 #x4100000100000000)) '((her :r1 0 :r2 2)))))
  (hcheck 'her-guard (fr cpu 0) #x3B80000000000000))
;; Underflow: X'00100000' / 2 needs characteristic -1. Mask zero: a true
;; zero; mask one: X'7F800000', X'0D'
(let ((cpu (hrun '((2 #x0010000000000000)) '((her :r1 0 :r2 2)))))
  (hcheck 'her-unf0 (fr cpu 0) 0)
  (hok 'her-unf0-exc cpu))
(let ((cpu (hrun '((2 #x0010000000000000)) '((her :r1 0 :r2 2)) :pm 2)))
  (hcheck 'her-unf1 (fr cpu 0) #x7F80000000000000)
  (hcheck 'her-unf1-exc (s390-exc cpu) +exc-exponent-underflow+))

;;; ---- LOAD ROUNDED [S370POP] 9-12 ----

;; LRER adds one at bit 32: X'4112345680000000' rounds up to X'41123457',
;; X'411234567FFFFFFF' stays X'41123456'; the right half of F0 is kept
(let ((cpu (hrun '((0 #x000000000BADF00D) (2 #x4112345680000000)
                   (4 #x411234567FFFFFFF) (6 #xC112345680000000))
                 '((ledr :r1 0 :r2 2) (ledr :r1 4 :r2 4) (ledr :r1 6 :r2 6)))))
  (hcheck 'lrer-up (fr cpu 0) #x411234570BADF00D)
  (hcheck 'lrer-down (fr cpu 4) #x411234567FFFFFFF)
  (hcheck 'lrer-neg (fr cpu 6) #xC112345780000000)
  (hok 'lrer-exc cpu))
;; A carry out of the fraction: one right shift, characteristic + 1
(let ((cpu (hrun '((2 #x41FFFFFF80000000)) '((ledr :r1 0 :r2 2)))))
  (hcheck 'lrer-carry (fr cpu 0) #x4210000000000000))
;; and at characteristic X'7F': X'00100000', X'0C'
(let ((cpu (hrun '((2 #x7FFFFFFF80000000)) '((ledr :r1 0 :r2 2)))))
  (hcheck 'lrer-ovf (fr cpu 0) #x0010000000000000)
  (hcheck 'lrer-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))
;; LRDR adds one at bit 72, the first fraction bit of the low-order part
(let ((cpu (hrun '((0 #x4112345678901234) (2 #x3380000000000000)) '((ldxr :r1 4 :r2 0)))))
  (hcheck 'lrdr-up (fr cpu 4) #x4112345678901235))
(let ((cpu (hrun '((0 #x4112345678901234) (2 #x337FFFFFFFFFFFFF)) '((ldxr :r1 4 :r2 0)))))
  (hcheck 'lrdr-down (fr cpu 4) #x4112345678901234))
(let ((cpu (hrun '((0 #x41FFFFFFFFFFFFFF) (2 #x3380000000000000)) '((ldxr :r1 6 :r2 0)))))
  (hcheck 'lrdr-carry (fr cpu 6) #x4210000000000000))

;;; ---- LOAD AND TEST, COMPLEMENT, POSITIVE, NEGATIVE [S370POP] 9-11, 9-12 ----

(defun hsign (insn v)
  "run INSN F0, F2 with F2 = V; the F0 left by it and the CC"
  (let ((cpu (hrun (list (list 0 #x0123456789ABCDEF) (list 2 v)) (list (list insn :r1 0 :r2 2)))))
    (list (fr cpu 0) (s390-cc cpu))))

(hcheck 'lcer (hsign 'lcer #x4110000000000000) (list #xC110000089ABCDEF 1))
(hcheck 'lcer-zero (hsign 'lcer #x0000000000000000) (list #x8000000089ABCDEF 0))
(hcheck 'lper (hsign 'lper #xC110000000000000) (list #x4110000089ABCDEF 2))
(hcheck 'lner (hsign 'lner #x4110000000000000) (list #xC110000089ABCDEF 1))
(hcheck 'lner-zero (hsign 'lner #x4100000000000000) (list #xC100000089ABCDEF 0))
(hcheck 'lter (hsign 'lter #x4110000000000000) (list #x4110000089ABCDEF 2))
(hcheck 'lter-minus0 (hsign 'lter #x8000000000000000) (list #x8000000089ABCDEF 0))
(hcheck 'ltdr (hsign 'ltdr #xC110000000000001) (list #xC110000000000001 1))
(hcheck 'ltdr-zero (hsign 'ltdr #xC100000000000000) (list #xC100000000000000 0))
(hcheck 'lcdr (hsign 'lcdr #xC110000000000000) (list #x4110000000000000 2))
(hcheck 'lpdr (hsign 'lpdr #xC110000000000000) (list #x4110000000000000 2))
(hcheck 'lndr (hsign 'lndr #x4110000000000000) (list #xC110000000000000 1))

;;; ---- Extended operands [S370POP] 9-3, 9-6, 9-13 ----

;; AXR: (1 + 16^-14 - 16^-28) + 16^-28 carries from the low-order part into
;; the high-order part; the low-order characteristic is X'41' - 14 = X'33'
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x33FFFFFFFFFFFFFF)
                   (4 #x4100000000000000) (6 #x3300000000000001))
                 '((axr :r1 0 :r2 4)))))
  (hcheck 'axr-hi (fr cpu 0) #x4110000000000001)
  (hcheck 'axr-lo (fr cpu 2) #x3300000000000000)
  (hcheck 'axr-cc (s390-cc cpu) 2)
  (hok 'axr-exc cpu))
;; SXR 1.0 - 1.0: both parts a true zero, CC 0
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x3300000000000000)
                   (4 #x4110000000000000) (6 #x3300000000000000))
                 '((sxr :r1 0 :r2 4)))))
  (hcheck 'sxr-hi (fr cpu 0) 0)
  (hcheck 'sxr-lo (fr cpu 2) 0)
  (hcheck 'sxr-cc (s390-cc cpu) 0))
;; AXR overflow: X'7F8...' + X'7F8...' carries to characteristic 128: high
;; part characteristic 0, low part 128 - 14 = X'72' (correct), X'0C'
(let ((cpu (hrun '((0 #x7F80000000000000) (2 #x7100000000000000)
                   (4 #x7F80000000000000) (6 #x7100000000000000))
                 '((axr :r1 0 :r2 4)))))
  (hcheck 'axr-ovf-hi (fr cpu 0) #x0010000000000000)
  (hcheck 'axr-ovf-lo (fr cpu 2) #x7200000000000000)
  (hcheck 'axr-ovf-exc (s390-exc cpu) +exc-exponent-overflow+))
;; MXR 1.5 x 2.0 = 3.0
(let ((cpu (hrun '((0 #x4118000000000000) (2 #x3300000000000000)
                   (4 #x4120000000000000) (6 #x3300000000000000))
                 '((mxr :r1 0 :r2 4)))))
  (hcheck 'mxr-hi (fr cpu 0) #x4130000000000000)
  (hcheck 'mxr-lo (fr cpu 2) #x3300000000000000))
;; MXR (1 + 16^-27)^2 = 1 + 2x16^-27 + 16^-54, truncated to 28 digits
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x3300000000000001)
                   (4 #x4110000000000000) (6 #x3300000000000001))
                 '((mxr :r1 0 :r2 4)))))
  (hcheck 'mxr-sq-hi (fr cpu 0) #x4110000000000000)
  (hcheck 'mxr-sq-lo (fr cpu 2) #x3300000000000002))
;; MXDR (1 + 16^-13)^2 = 1 + 2x16^-13 + 16^-26, exact in 28 digits
(let ((cpu (hrun '((0 #x4110000000000001) (2 #x4110000000000001)) '((mxdr :r1 0 :r2 2)))))
  (hcheck 'mxdr-hi (fr cpu 0) #x4110000000000002)
  (hcheck 'mxdr-lo (fr cpu 2) #x3300000000000010))
;; MXD from storage: 2.0 x 2.0 = 4.0 in the pair F4, F6
(let ((cpu (hrun '((4 #x4120000000000000) (6 #x1234567812345678)) '((mxd :r1 4 :x2 0 :b1 0 :d1 #x800))
                 :mem64 '((#x800 #x4120000000000000)))))
  (hcheck 'mxd-hi (fr cpu 4) #x4140000000000000)
  (hcheck 'mxd-lo (fr cpu 6) #x3300000000000000))

;;; ---- Specification: FPRs 0, 2, 4, 6; extended pairs 0, 4 [S370POP] 9-2 ----

(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4110000000000000)) '((aer :r1 1 :r2 2)))))
  (hcheck 'aer-spec (s390-exc cpu) +exc-specification+))
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4110000000000000)) '((aer :r1 0 :r2 3)))))
  (hcheck 'aer-spec2 (s390-exc cpu) +exc-specification+)
  (hcheck 'aer-spec2-kept (fr cpu 0) #x4110000000000000))
(let ((cpu (hrun nil '((axr :r1 2 :r2 4)))))
  (hcheck 'axr-spec (s390-exc cpu) +exc-specification+))
(let ((cpu (hrun nil '((mxdr :r1 0 :r2 8)))))
  (hcheck 'mxdr-spec (s390-exc cpu) +exc-specification+))
(let ((cpu (hrun nil '((ldxr :r1 0 :r2 2)))))
  (hcheck 'lrdr-spec (s390-exc cpu) +exc-specification+))

;;; ---- The same description in the later models ----

(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4080000000000000)) '((aer :r1 0 :r2 2)) :model :esa390)))
  (hcheck 'esa390-aer (fr cpu 0) #x4118000000000000))
(let ((cpu (hrun '((0 #x4110000000000000) (2 #x4080000000000000)) '((aer :r1 0 :r2 2)) :model :zarch)))
  (hcheck 'zarch-aer (fr cpu 0) #x4118000000000000))

(format t "PASS s390_hfp~%")
